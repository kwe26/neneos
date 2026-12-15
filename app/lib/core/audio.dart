import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// An output (sink) or input (source) of the sound server.
class AudioDevice {
  AudioDevice(this.name, this.description, {this.isDefault = false});
  final String name; // PulseAudio/PipeWire node name
  final String description;
  final bool isDefault;
}

/// Sound through PipeWire (pipewire + wireplumber + pipewire-pulse run in the
/// kiosk user's systemd --user session). Volume and mute of the default
/// output follow the user's settings; system sounds are WAVs from
/// /usr/share/nene/sounds played with pw-play (or paplay).
class AudioService extends ChangeNotifier {
  AudioService._();
  static final AudioService I = AudioService._();

  static const soundDir = '/usr/share/nene/sounds';

  bool available = false;
  List<AudioDevice> outputs = [];
  List<AudioDevice> inputs = [];
  double micVolume = 1.0;
  bool micMuted = false;

  Future<void> init() async {
    available = await _ok('wpctl', ['status']);
    if (!available) {
      // the user session may still be starting the server: try again shortly
      for (var i = 0; i < 10 && !available; i++) {
        await Future.delayed(const Duration(seconds: 2));
        available = await _ok('wpctl', ['status']);
      }
    }
    if (available) {
      await refresh();
      if (_pending != null) unawaited(_applyNow());
    }
    notifyListeners();
  }

  /// Outputs, inputs and the microphone level.
  Future<void> refresh() async {
    if (!available) return;
    final defSink = (await _out('pactl', ['get-default-sink'])).trim();
    final defSource = (await _out('pactl', ['get-default-source'])).trim();
    outputs = await _list('sinks', defSink);
    inputs = (await _list('sources', defSource)).where((d) => !d.name.endsWith('.monitor')).toList();
    final mic = await _out('wpctl', ['get-volume', '@DEFAULT_AUDIO_SOURCE@']);
    final m = RegExp(r'Volume:\s*([\d.]+)').firstMatch(mic);
    if (m != null) micVolume = double.tryParse(m.group(1)!) ?? micVolume;
    micMuted = mic.contains('MUTED');
    notifyListeners();
  }

  Future<List<AudioDevice>> _list(String kind, String def) async {
    try {
      final j = jsonDecode(await _out('pactl', ['--format=json', 'list', kind])) as List;
      return [
        for (final d in j.cast<Map>())
          AudioDevice(d['name'] as String, (d['description'] as String?) ?? d['name'] as String, isDefault: d['name'] == def),
      ];
    } catch (_) {
      // older pactl without JSON: "short" lists (index, name, ...)
      final out = await _out('pactl', ['list', 'short', kind]);
      return [
        for (final l in out.split('\n').where((l) => l.trim().isNotEmpty))
          if (l.split('\t').length > 1) AudioDevice(l.split('\t')[1], l.split('\t')[1], isDefault: l.split('\t')[1] == def),
      ];
    }
  }

  Future<void> setOutput(String name) async {
    await _ok('pactl', ['set-default-sink', name]);
    await refresh();
    if (_last != null) unawaited(_applyNow(force: true));
    play('volume');
  }

  Future<void> setInput(String name) async {
    await _ok('pactl', ['set-default-source', name]);
    await refresh();
  }

  Future<void> setMicVolume(double v) async {
    micVolume = v;
    notifyListeners();
    await _ok('wpctl', ['set-volume', '@DEFAULT_AUDIO_SOURCE@', v.toStringAsFixed(2)]);
  }

  Future<void> setMicMuted(bool m) async {
    micMuted = m;
    notifyListeners();
    await _ok('wpctl', ['set-mute', '@DEFAULT_AUDIO_SOURCE@', m ? '1' : '0']);
  }

  // ------------------------------------------------------------ output level

  (double, bool)? _pending;
  (double, bool)? _last;
  bool _busy = false;

  /// Make the default output's volume/mute match; coalesces quick changes
  /// (a dragged slider) so wpctl runs at most one at a time.
  void apply(double volume, bool muted) {
    _pending = (volume, muted);
    if (available && !_busy) unawaited(_applyNow());
  }

  Future<void> _applyNow({bool force = false}) async {
    if (force && _pending == null) _pending = _last;
    _busy = true;
    while (_pending != null) {
      final (v, m) = _pending!;
      _pending = null;
      if (force || _last?.$1 != v) await _ok('wpctl', ['set-volume', '@DEFAULT_AUDIO_SINK@', v.clamp(0, 1.5).toStringAsFixed(2)]);
      if (force || _last?.$2 != m) await _ok('wpctl', ['set-mute', '@DEFAULT_AUDIO_SINK@', m ? '1' : '0']);
      _last = (v, m);
      force = false;
    }
    _busy = false;
  }

  // ------------------------------------------------------------------ sounds

  DateTime _lastTick = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _trailing;

  /// The tick heard while dragging a volume slider: at most every 120 ms,
  /// plus one at the end so the final level is heard.
  void volumeFeedback() {
    final now = DateTime.now();
    _trailing?.cancel();
    if (now.difference(_lastTick) > const Duration(milliseconds: 120)) {
      _lastTick = now;
      play('volume');
    } else {
      _trailing = Timer(const Duration(milliseconds: 140), () {
        _lastTick = DateTime.now();
        play('volume');
      });
    }
  }

  /// Play one of the system sounds (volume, notify, login, error, plug, unplug).
  void play(String sound) {
    if (!available) return;
    final f = '$soundDir/$sound.wav';
    if (!File(f).existsSync()) return;
    // give the server a moment to apply a volume change first
    Future.delayed(const Duration(milliseconds: 15), () async {
      try {
        await Process.start('pw-play', ['--media-role', 'Notification', f], mode: ProcessStartMode.detached);
      } catch (_) {
        try {
          await Process.start('paplay', [f], mode: ProcessStartMode.detached);
        } catch (_) {}
      }
    });
  }

  // ------------------------------------------------------------------ helpers

  static Future<bool> _ok(String cmd, List<String> args) async {
    try {
      final r = await Process.run(cmd, args).timeout(const Duration(seconds: 5));
      return r.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  static Future<String> _out(String cmd, List<String> args) async {
    try {
      final r = await Process.run(cmd, args).timeout(const Duration(seconds: 5));
      return r.exitCode == 0 ? r.stdout as String : '';
    } catch (_) {
      return '';
    }
  }
}
