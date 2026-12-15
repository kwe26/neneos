import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../wm/switcher.dart';
import 'audio.dart';
import 'backlight.dart';
import 'os.dart';

/// What a flyout shows: an icon with a level bar (volume, brightness) or a
/// short text (Caps Lock on, Airplane mode off, …).
class Flyout {
  const Flyout(this.icon, {this.value, this.text, this.muted = false});
  final IconData icon;
  final double? value; // 0–1 (volume may go to 1.5)
  final String? text;
  final bool muted;
}

/// Volume, brightness, media and other hardware keys (grabbed natively in
/// linux/runner/nene_keys.cc, so they work whichever window has the
/// keyboard) and the flyouts they show.
class HotKeys {
  HotKeys._();
  static final HotKeys I = HotKeys._();

  static const _channel = MethodChannel('nene/keys');

  final flyout = ValueNotifier<Flyout?>(null);
  Timer? _hide;
  int _shown = 0;

  NeneOS get _os => NeneOS.I;

  void init() {
    _channel.setMethodCallHandler((call) async {
      final a = (call.arguments as Map?)?.cast<String, Object?>() ?? const {};
      switch (call.method) {
        case 'key':
          await _key(a['name'] as String? ?? '', shift: a['shift'] == true);
        case 'indicator':
          _indicator(a['caps'] == true, a['num'] == true);
        case 'switch':
          WindowSwitcher.I.step(a['step'] as int? ?? 1);
        case 'switchCommit':
          WindowSwitcher.I.commit();
        case 'switchCancel':
          WindowSwitcher.I.cancel();
      }
      return null;
    });
    Backlight.I.init();
  }

  /// Show a flyout for 1.6 s (also used by the volume/brightness sliders).
  void show(Flyout f) {
    flyout.value = f;
    final id = ++_shown;
    _hide?.cancel();
    _hide = Timer(const Duration(milliseconds: 1600), () {
      if (_shown == id) flyout.value = null;
    });
  }

  bool? _caps, _num;

  void _indicator(bool caps, bool num) {
    if (_caps != null && caps != _caps) {
      show(Flyout(Icons.keyboard_capslock, text: caps ? 'Caps Lock on' : 'Caps Lock off'));
    } else if (_num != null && num != _num) {
      show(Flyout(Icons.dialpad, text: num ? 'Num Lock on' : 'Num Lock off'));
    }
    _caps = caps;
    _num = num;
  }

  Future<void> _key(String name, {bool shift = false}) async {
    final os = _os;
    // locked: only what can't reveal anything
    const lockedOk = {'volumeUp', 'volumeDown', 'mute', 'micMute', 'brightnessUp', 'brightnessDown', 'kbdUp', 'kbdDown', 'kbdToggle', 'play', 'pause', 'stop', 'next', 'previous'};
    if (os.locked && !lockedOk.contains(name)) return;
    switch (name) {
      case 'volumeUp' || 'volumeDown':
        final step = shift ? 0.01 : 0.05;
        final up = name == 'volumeUp';
        final v = ((os.prefs.volume + (up ? step : -step)) * 100).round() / 100;
        os.updatePrefs((p) {
          p.volume = v.clamp(0.0, 1.0);
          p.muted = false;
        });
        os.volumeFeedback();
        _volumeFlyout();
      case 'mute':
        os.updatePrefs((p) => p.muted = !p.muted);
        _volumeFlyout();
      case 'micMute':
        final a = AudioService.I;
        await a.setMicMuted(!a.micMuted);
        show(Flyout(a.micMuted ? Icons.mic_off : Icons.mic, text: a.micMuted ? 'Microphone off' : 'Microphone on'));
      case 'brightnessUp' || 'brightnessDown':
        final up = name == 'brightnessUp';
        double v;
        if (Backlight.I.available) {
          v = await Backlight.I.step(up);
        } else {
          // no backlight to control (desktop monitor, VM): dim the picture
          v = (os.prefs.brightness + (up ? 0.05 : -0.05)).clamp(0.2, 1.0);
          os.updatePrefs((p) => p.brightness = v);
        }
        show(Flyout(_brightnessIcon(v), value: v));
      case 'kbdUp' || 'kbdDown' || 'kbdToggle':
        if (!Backlight.I.hasKeyboard) {
          show(const Flyout(Icons.keyboard_alt_outlined, text: 'No keyboard backlight'));
          return;
        }
        final v = await Backlight.I.keyboardStep(name == 'kbdUp' ? 1 : name == 'kbdDown' ? -1 : 0);
        show(Flyout(v > 0 ? Icons.keyboard : Icons.keyboard_outlined, value: v));
      case 'touchpadToggle' || 'touchpadOn' || 'touchpadOff':
        final on = name == 'touchpadOn' || (name == 'touchpadToggle' && !os.prefs.touchpadEnabled);
        os.updatePrefs((p) => p.touchpadEnabled = on);
        show(Flyout(on ? Icons.touch_app_outlined : Icons.do_not_touch_outlined, text: on ? 'Touchpad on' : 'Touchpad off'));
      case 'airplane':
        // many laptops switch the radios in firmware and only report the
        // key: look before toggling
        await Future<void>.delayed(const Duration(milliseconds: 250));
        await os.net.refresh();
        final on = !os.net.airplane;
        await os.net.setAirplane(on);
        show(Flyout(on ? Icons.airplanemode_active : Icons.airplanemode_inactive,
            text: on ? 'Airplane mode on' : 'Airplane mode off'));
      case 'display':
        os.openApp('settings'); // System › Display comes first
      case 'play' || 'pause' || 'stop' || 'next' || 'previous':
        final ok = await _media(name);
        show(Flyout(
          switch (name) {
            'next' => Icons.skip_next,
            'previous' => Icons.skip_previous,
            'stop' => Icons.stop,
            _ => Icons.play_arrow,
          },
          text: ok
              ? switch (name) {
                  'next' => 'Next track',
                  'previous' => 'Previous track',
                  'stop' => 'Stop',
                  _ => 'Play / pause',
                }
              : 'Nothing is playing',
        ));
      case 'calculator':
        os.openApp('calculator');
      case 'files':
        os.openApp('files');
      case 'browser':
        os.openApp('browser');
      case 'settings':
        os.openApp('settings');
      case 'search':
        os.toggleLauncher(true);
      case 'lock':
        os.lock();
    }
  }

  void _volumeFlyout() {
    final p = _os.prefs;
    final v = p.muted ? 0.0 : p.volume;
    show(Flyout(
      p.muted || v == 0 ? Icons.volume_off : v < 0.34 ? Icons.volume_mute : v < 0.67 ? Icons.volume_down : Icons.volume_up,
      value: p.volume,
      muted: p.muted,
    ));
  }

  static IconData _brightnessIcon(double v) => v < 0.34
      ? Icons.brightness_low
      : v < 0.67
          ? Icons.brightness_medium
          : Icons.brightness_high;

  /// Media keys go to every MPRIS player on the session bus (Firefox, music
  /// apps): true if there was one.
  static Future<bool> _media(String key) async {
    try {
      final r = await Process.run('dbus-send', [
        '--session', '--print-reply', '--dest=org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus.ListNames',
      ]);
      final players = RegExp(r'"(org\.mpris\.MediaPlayer2\.[^"]+)"').allMatches(r.stdout as String).map((m) => m.group(1)!).toList();
      if (players.isEmpty) return false;
      final method = switch (key) {
        'next' => 'Next',
        'previous' => 'Previous',
        'stop' => 'Stop',
        'pause' => 'Pause',
        _ => 'PlayPause',
      };
      for (final p in players) {
        await Process.run('dbus-send', ['--session', '--type=method_call', '--dest=$p', '/org/mpris/MediaPlayer2', 'org.mpris.MediaPlayer2.Player.$method']);
      }
      return true;
    } catch (_) {
      return false;
    }
  }
}

/// The flyout, centred above the taskbar.
class FlyoutLayer extends StatelessWidget {
  const FlyoutLayer({super.key, required this.bottom});
  final double bottom;

  static const size = Size(300, 56);

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Flyout?>(
      valueListenable: HotKeys.I.flyout,
      builder: (context, f, _) {
        return Positioned(
          left: 0,
          right: 0,
          bottom: bottom,
          child: IgnorePointer(
            child: Center(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 160),
                transitionBuilder: (c, a) => FadeTransition(
                  opacity: a,
                  child: SlideTransition(position: Tween(begin: const Offset(0, 0.25), end: Offset.zero).animate(a), child: c),
                ),
                child: f == null ? const SizedBox.shrink() : _FlyoutCard(key: ValueKey(f.value == null ? f.text : f.icon), f: f),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _FlyoutCard extends StatelessWidget {
  const _FlyoutCard({super.key, required this.f});
  final Flyout f;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final v = f.value;
    return Material(
      elevation: 8,
      color: scheme.surfaceContainerHigh.withValues(alpha: 0.96),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: SizedBox(
        width: v == null ? null : FlyoutLayer.size.width,
        height: FlyoutLayer.size.height,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(f.icon, size: 22, color: f.muted ? scheme.onSurfaceVariant : scheme.primary),
            const SizedBox(width: 14),
            if (v != null) ...[
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(end: v.clamp(0.0, 1.0)),
                    duration: const Duration(milliseconds: 120),
                    builder: (_, x, _) => LinearProgressIndicator(
                      value: x,
                      minHeight: 6,
                      backgroundColor: scheme.surfaceContainerHighest,
                      color: f.muted ? scheme.onSurfaceVariant : scheme.primary,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              SizedBox(
                width: 34,
                child: Text(f.muted ? 'Off' : '${(v * 100).round()}', textAlign: TextAlign.right, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
              ),
            ] else
              Text(f.text ?? '', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
          ]),
        ),
      ),
    );
  }
}
