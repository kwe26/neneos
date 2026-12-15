import 'dart:io';

/// Read-only system facts and the few X11 knobs the sandboxed user can turn.
class SystemInfo {
  static String _read(String path) {
    try {
      return File(path).readAsStringSync().trim();
    } catch (_) {
      return '';
    }
  }

  static Map<String, String> osRelease() {
    final m = <String, String>{};
    for (final line in _read('/etc/os-release').split('\n')) {
      final i = line.indexOf('=');
      if (i > 0) m[line.substring(0, i)] = line.substring(i + 1).replaceAll('"', '');
    }
    return m;
  }

  static String get osName => osRelease()['PRETTY_NAME'] ?? 'NeneOS';
  static String get kernel => _read('/proc/sys/kernel/osrelease');
  static String get hostname => Platform.localHostname;

  static String get cpuModel {
    for (final line in _read('/proc/cpuinfo').split('\n')) {
      if (line.startsWith('model name')) return line.split(':').last.trim();
    }
    return 'Unknown processor';
  }

  static int _memKb(String key) {
    for (final line in _read('/proc/meminfo').split('\n')) {
      if (line.startsWith(key)) return int.tryParse(RegExp(r'\d+').stringMatch(line) ?? '') ?? 0;
    }
    return 0;
  }

  static int get memTotalMb => _memKb('MemTotal') ~/ 1024;
  static int get memAvailableMb => _memKb('MemAvailable') ~/ 1024;

  static Duration get uptime =>
      Duration(seconds: double.tryParse(_read('/proc/uptime').split(' ').first)?.toInt() ?? 0);

  static String formatDuration(Duration d) {
    final h = d.inHours, m = d.inMinutes % 60;
    if (h > 0) return '$h h $m min';
    return '$m min ${d.inSeconds % 60} s';
  }

  static bool get isLiveSession => _read('/proc/cmdline').contains('boot=live');
  static String get cmdline => _read('/proc/cmdline');

  /// Security status of this very process (the sandbox the kiosk runs in).
  static Map<String, String> sandbox() {
    final m = <String, String>{};
    for (final line in _read('/proc/self/status').split('\n')) {
      for (final k in const ['Uid', 'NoNewPrivs', 'CapEff', 'CapBnd', 'Seccomp']) {
        if (line.startsWith('$k:')) m[k] = line.substring(k.length + 1).trim().split(RegExp(r'\s+')).first;
      }
    }
    m['User'] = Platform.environment['USER'] ?? Platform.environment['LOGNAME'] ?? '?';
    return m;
  }

  static Future<List<Map<String, String>>> networkInterfaces() async {
    final out = <Map<String, String>>[];
    final addrs = <String, List<String>>{};
    try {
      for (final i in await NetworkInterface.list(includeLoopback: true, includeLinkLocal: true)) {
        addrs[i.name] = i.addresses.map((a) => a.address).toList();
      }
    } catch (_) {}
    try {
      for (final e in Directory('/sys/class/net').listSync()) {
        final name = e.uri.pathSegments.where((s) => s.isNotEmpty).last;
        out.add({
          'name': name,
          'state': _read('${e.path}/operstate'),
          'mac': _read('${e.path}/address'),
          'mtu': _read('${e.path}/mtu'),
          'type': Directory('${e.path}/wireless').existsSync()
              ? 'Wi-Fi'
              : (name == 'lo' ? 'Loopback' : 'Ethernet'),
          'addresses': (addrs[name] ?? const []).join(', '),
        });
      }
    } catch (_) {}
    return out;
  }

  static bool get online {
    try {
      for (final e in Directory('/sys/class/net').listSync()) {
        final name = e.uri.pathSegments.where((s) => s.isNotEmpty).last;
        if (name != 'lo' && _read('${e.path}/operstate') == 'up') return true;
      }
    } catch (_) {}
    return false;
  }

  static int? get batteryPercent {
    try {
      for (final e in Directory('/sys/class/power_supply').listSync()) {
        if (_read('${e.path}/type') == 'Battery') return int.tryParse(_read('${e.path}/capacity'));
      }
    } catch (_) {}
    return null;
  }

  static Future<List<Map<String, String>>> disks() async {
    try {
      final r = await Process.run('df', ['-hP', '/', Platform.environment['HOME'] ?? '/home']);
      final lines = (r.stdout as String).trim().split('\n').skip(1);
      final seen = <String>{};
      return [
        for (final l in lines)
          if (seen.add(l))
            () {
              final p = l.split(RegExp(r'\s+'));
              return {'fs': p[0], 'size': p[1], 'used': p[2], 'avail': p[3], 'pct': p[4], 'mount': p[5]};
            }(),
      ];
    } catch (_) {
      return [];
    }
  }

  // ---------------------------------------------------------------- X11 knobs

  static Future<ProcessResult?> _run(String cmd, List<String> args) async {
    try {
      return await Process.run(cmd, args);
    } catch (_) {
      return null;
    }
  }

  /// xrandr outputs -> list of modes; current mode marked.
  static Future<List<DisplayOutput>> displays() async {
    final r = await _run('xrandr', ['--query']);
    if (r == null || r.exitCode != 0) return [];
    final outs = <DisplayOutput>[];
    DisplayOutput? cur;
    for (final line in (r.stdout as String).split('\n')) {
      final m = RegExp(r'^(\S+) connected(?: primary)? ?(\d+x\d+\+\d+\+\d+)?').firstMatch(line);
      if (m != null) {
        cur = DisplayOutput(m.group(1)!, primary: line.contains(' primary'));
        outs.add(cur);
        continue;
      }
      if (line.contains(' disconnected')) {
        cur = null;
        continue;
      }
      final mm = RegExp(r'^\s+(\d+x\d+)\s+(.*)$').firstMatch(line);
      if (mm != null && cur != null) {
        cur.modes.add(mm.group(1)!);
        final rates = mm.group(2)!;
        if (rates.contains('*')) {
          cur.current = mm.group(1)!;
          cur.rate = RegExp(r'([\d.]+)\*').firstMatch(rates)?.group(1) ?? '';
        }
      }
    }
    return outs;
  }

  /// Switch [output] to [mode] and remember it for the next boot
  /// (/opt/nene/display reads ~/.config/nene/display).
  static Future<bool> setMode(String output, String mode) async {
    final ok = (await _run('xrandr', ['--output', output, '--mode', mode]))?.exitCode == 0;
    if (ok) {
      try {
        final home = Platform.environment['HOME'] ?? '/tmp';
        final f = File('$home/.config/nene/display');
        await f.parent.create(recursive: true);
        await f.writeAsString('$output $mode\n');
      } catch (_) {}
    }
    return ok;
  }

  static Future<bool> setRotation(String output, String rotation) async =>
      (await _run('xrandr', ['--output', output, '--rotate', rotation]))?.exitCode == 0;

  static Future<void> applyInput({required int delay, required int rate}) async {
    await _run('xset', ['r', 'rate', '$delay', '$rate']);
  }

  static Future<void> applyScreenBlank(int minutes) async {
    if (minutes <= 0) {
      await _run('xset', ['s', 'off', '-dpms']);
    } else {
      await _run('xset', ['s', '${minutes * 60}', '${minutes * 60}']);
      await _run('xset', ['+dpms', 'dpms', '${minutes * 60}', '${minutes * 60}', '${minutes * 60}']);
    }
  }
}

class DisplayOutput {
  DisplayOutput(this.name, {this.primary = false});
  final String name;
  final bool primary;
  final List<String> modes = [];
  String current = '';
  String rate = '';
}
