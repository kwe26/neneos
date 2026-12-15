import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Mouse and touchpad settings, applied to every libinput pointer device of
/// the X server with xinput (and again when a device is plugged in).
class InputSettings {
  const InputSettings({
    required this.mouseSpeed,
    required this.mouseAccel,
    required this.mouseNatural,
    required this.leftHanded,
    required this.middleEmulation,
    required this.touchpadEnabled,
    required this.touchpadSpeed,
    required this.tapToClick,
    required this.tapDrag,
    required this.touchpadNatural,
    required this.twoFingerScroll,
    required this.clickFinger,
    required this.disableWhileTyping,
  });

  final double mouseSpeed; // -1 … 1
  final bool mouseAccel;
  final bool mouseNatural;
  final bool leftHanded;
  final bool middleEmulation;
  final bool touchpadEnabled;
  final double touchpadSpeed; // -1 … 1
  final bool tapToClick;
  final bool tapDrag;
  final bool touchpadNatural;
  final bool twoFingerScroll; // else edge scrolling
  final bool clickFinger; // right click = two fingers (else bottom-right corner)
  final bool disableWhileTyping;

  String get key => [
        mouseSpeed, mouseAccel, mouseNatural, leftHanded, middleEmulation, touchpadEnabled, touchpadSpeed,
        tapToClick, tapDrag, touchpadNatural, twoFingerScroll, clickFinger, disableWhileTyping,
      ].join('/');
}

class PointerDevice {
  PointerDevice(this.id, this.name, this.props);
  final int id;
  final String name;
  final Map<String, String> props; // property name -> current values
  bool get touchpad => props.containsKey('libinput Tapping Enabled');
}

class InputService extends ChangeNotifier {
  InputService._();
  static final InputService I = InputService._();

  List<PointerDevice> devices = [];
  bool get hasTouchpad => devices.any((d) => d.touchpad);
  bool get hasMouse => devices.any((d) => !d.touchpad);

  InputSettings? _settings;
  String _ids = '';
  Timer? _watch;

  /// Apply [s] now and to devices plugged in later.
  void apply(InputSettings s) {
    final changed = _settings?.key != s.key;
    _settings = s;
    _watch ??= Timer.periodic(const Duration(seconds: 4), (_) => _checkHotplug());
    if (changed) unawaited(_applyAll());
  }

  Future<void> _checkHotplug() async {
    final ids = await _out(['list', '--id-only']);
    if (ids != _ids) {
      _ids = ids;
      await _applyAll();
    }
  }

  Future<void> scan() async {
    final out = await _out(['list', '--short']);
    _ids = await _out(['list', '--id-only']);
    final list = <PointerDevice>[];
    for (final line in out.split('\n')) {
      // "⎜   ↳ SynPS/2 Synaptics TouchPad   id=12   [slave  pointer  (2)]"
      final m = RegExp(r'↳\s*(.+?)\s+id=(\d+)\s+\[slave\s+pointer').firstMatch(line);
      if (m == null) continue;
      final name = m.group(1)!.trim();
      if (name.contains('XTEST') || name.startsWith('Virtual core')) continue;
      final id = int.parse(m.group(2)!);
      final props = <String, String>{};
      for (final p in (await _out(['list-props', '$id'])).split('\n')) {
        final pm = RegExp(r'^\s*(.+?) \(\d+\):\s*(.*)$').firstMatch(p);
        if (pm != null) props[pm.group(1)!] = pm.group(2)!;
      }
      if (!props.keys.any((k) => k.startsWith('libinput '))) continue; // not a libinput device
      list.add(PointerDevice(id, name, props));
    }
    devices = list;
    notifyListeners();
  }

  Future<void> _applyAll() async {
    final s = _settings;
    if (s == null) return;
    await scan();
    for (final d in devices) {
      Future<void> set(String prop, List<String> values) async {
        if (!d.props.containsKey(prop)) return;
        await _out(['set-prop', '${d.id}', prop, ...values]);
      }

      String b(bool v) => v ? '1' : '0';
      await set('libinput Left Handed Enabled', [b(s.leftHanded)]);
      if (d.touchpad) {
        await set('Device Enabled', [b(s.touchpadEnabled)]);
        await set('libinput Accel Speed', [s.touchpadSpeed.toStringAsFixed(2)]);
        await set('libinput Tapping Enabled', [b(s.tapToClick)]);
        await set('libinput Tapping Drag Enabled', [b(s.tapDrag)]);
        await set('libinput Natural Scrolling Enabled', [b(s.touchpadNatural)]);
        await set('libinput Disable While Typing Enabled', [b(s.disableWhileTyping)]);
        // scroll method: two-finger, edge, button (as many values as offered)
        final avail = d.props['libinput Scroll Methods Available']?.split(',').map((v) => v.trim()).toList();
        if (avail != null && avail.length >= 2) {
          final wantTwo = s.twoFingerScroll && avail[0] == '1';
          final wantEdge = !wantTwo && avail[1] == '1';
          await set('libinput Scroll Method Enabled', [b(wantTwo), b(wantEdge), if (avail.length > 2) '0']);
        }
        final clicks = d.props['libinput Click Methods Available']?.split(',').map((v) => v.trim()).toList();
        if (clicks != null && clicks.length == 2 && clicks.contains('1')) {
          final finger = s.clickFinger && clicks[1] == '1';
          await set('libinput Click Method Enabled', [b(!finger && clicks[0] == '1'), b(finger)]);
        }
      } else {
        await set('libinput Accel Speed', [s.mouseSpeed.toStringAsFixed(2)]);
        await set('libinput Natural Scrolling Enabled', [b(s.mouseNatural)]);
        await set('libinput Middle Emulation Enabled', [b(s.middleEmulation)]);
        // acceleration profile: adaptive, flat[, custom]
        final n = d.props['libinput Accel Profiles Available']?.split(',').length ?? 0;
        if (n >= 2) {
          await set('libinput Accel Profile Enabled', [b(s.mouseAccel), b(!s.mouseAccel), for (var i = 2; i < n; i++) '0']);
        }
      }
    }
  }

  static Future<String> _out(List<String> args) async {
    try {
      final r = await Process.run('xinput', args).timeout(const Duration(seconds: 4));
      return r.exitCode == 0 ? r.stdout as String : '';
    } catch (_) {
      return '';
    }
  }
}
