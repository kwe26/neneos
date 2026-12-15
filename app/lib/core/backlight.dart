import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Screen and keyboard backlights of laptops.
///
/// The kiosk can't write /sys (it runs with ProtectKernelTunables and no
/// capabilities), so changes go through systemd-logind's
/// Session.SetBrightness, which lets the user of the active session set the
/// backlight of their seat. Reading is plain sysfs.
class Backlight extends ChangeNotifier {
  Backlight._();
  static final Backlight I = Backlight._();

  BacklightDevice? screen;
  BacklightDevice? keyboard;

  bool get available => screen != null;
  bool get hasKeyboard => keyboard != null;

  /// 0–1 of the screen backlight.
  double get level => screen?.fraction ?? 1;
  double get keyboardLevel => keyboard?.fraction ?? 0;
  int get keyboardSteps => keyboard?.max ?? 0;

  void init() {
    screen = _pickScreen();
    keyboard = _pickKeyboard();
    screen?.read();
    keyboard?.read();
    notifyListeners();
  }

  /// The best panel backlight, as GNOME picks it: firmware, then platform,
  /// then raw (GPU driver) interfaces.
  static BacklightDevice? _pickScreen() {
    final dir = Directory('/sys/class/backlight');
    if (!dir.existsSync()) return null;
    final found = <BacklightDevice>[];
    for (final e in dir.listSync()) {
      final name = e.path.split('/').last;
      try {
        final type = File('${e.path}/type').readAsStringSync().trim();
        final max = int.parse(File('${e.path}/max_brightness').readAsStringSync().trim());
        if (max > 0) found.add(BacklightDevice('backlight', name, e.path, max, type));
      } catch (_) {}
    }
    const order = ['firmware', 'platform', 'raw'];
    found.sort((a, b) => order.indexOf(a.type).compareTo(order.indexOf(b.type)));
    return found.firstOrNull;
  }

  static BacklightDevice? _pickKeyboard() {
    final dir = Directory('/sys/class/leds');
    if (!dir.existsSync()) return null;
    for (final e in dir.listSync()) {
      final name = e.path.split('/').last;
      if (!name.contains('kbd_backlight')) continue;
      try {
        final max = int.parse(File('${e.path}/max_brightness').readAsStringSync().trim());
        if (max > 0) return BacklightDevice('leds', name, e.path, max, 'kbd');
      } catch (_) {}
    }
    return null;
  }

  /// Set the screen to [v] (0–1); never fully dark from here.
  Future<void> set(double v) async {
    final d = screen;
    if (d == null) return;
    final minRaw = d.max >= 20 ? (d.max * 0.01).ceil() : 1;
    await d.write((v.clamp(0, 1) * d.max).round().clamp(minRaw, d.max));
    notifyListeners();
  }

  /// One key press: 5 % steps (fine steps near the bottom).
  Future<double> step(bool up) async {
    final d = screen;
    if (d == null) return 1;
    d.read(); // the firmware may have changed it too
    final cur = d.fraction;
    final delta = cur < 0.1 && !up || cur < 0.05 ? 0.01 : 0.05;
    await set(up ? cur + delta : cur - delta);
    return level;
  }

  Future<double> keyboardStep(int dir) async {
    final d = keyboard;
    if (d == null) return 0;
    d.read();
    final steps = d.max <= 10 ? 1 : (d.max / 10).ceil();
    int next;
    if (dir == 0) {
      // toggle: cycle 0 → … → max → 0, like most laptops' Fn key
      next = d.raw >= d.max ? 0 : (d.raw + steps).clamp(0, d.max);
    } else {
      next = (d.raw + dir * steps).clamp(0, d.max);
    }
    await d.write(next);
    notifyListeners();
    return d.fraction;
  }
}

class BacklightDevice {
  BacklightDevice(this.subsystem, this.name, this.path, this.max, this.type);
  final String subsystem, name, path, type;
  final int max;
  int raw = 0;

  double get fraction => max == 0 ? 0 : raw / max;

  void read() {
    for (final f in ['actual_brightness', 'brightness']) {
      try {
        raw = int.parse(File('$path/$f').readAsStringSync().trim());
        return;
      } catch (_) {}
    }
  }

  Timer? _settle;
  int? _pending;
  bool _busy = false;

  /// Coalesced: a dragged slider sends many values, busctl runs one at a time.
  Future<void> write(int value) async {
    raw = value;
    _pending = value;
    if (_busy) return;
    _busy = true;
    while (_pending != null) {
      final v = _pending!;
      _pending = null;
      try {
        await Process.run('busctl', [
          'call', 'org.freedesktop.login1', '/org/freedesktop/login1/session/auto',
          'org.freedesktop.login1.Session', 'SetBrightness', 'ssu', subsystem, name, '$v',
        ]);
      } catch (_) {}
    }
    _busy = false;
    _settle?.cancel();
    _settle = Timer(const Duration(milliseconds: 300), read);
  }
}
