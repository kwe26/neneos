import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'apps.dart';
import 'os.dart';

/// Desktop notifications from other apps: linux/runner/nene_notify.cc owns
/// org.freedesktop.Notifications on the session bus and forwards each one
/// here; they become ordinary NeneOS toasts (with the app's icon or picture
/// and its buttons) and go to the notification list in Quick settings.
/// Android apps' notifications arrive the same way (ATL sends them through
/// GLib's freedesktop backend).
class NotificationServer {
  NotificationServer._();
  static final NotificationServer I = NotificationServer._();

  static const _channel = MethodChannel('nene/notify');

  /// The sender's id -> the toast showing it.
  final Map<int, Toast> _live = {};

  NeneOS get _os => NeneOS.I;

  void init() {
    _channel.setMethodCallHandler((call) async {
      final a = (call.arguments as Map?)?.cast<String, Object?>() ?? const {};
      switch (call.method) {
        case 'notify':
          _notify(a);
        case 'close':
          final t = _live[a['id'] as int? ?? 0];
          if (t != null) _os.dismissToast(t, reason: 3, forget: true);
      }
      return null;
    });
  }

  void _invoke(String method, Map<String, Object?> args) {
    _channel.invokeMethod(method, args).catchError((_) => null);
  }

  void _notify(Map<String, Object?> a) {
    final id = a['id'] as int? ?? 0;
    final appName = (a['app'] as String? ?? '').trim();
    final entry = (a['desktopEntry'] as String? ?? '').trim();
    final summary = (a['summary'] as String? ?? '').trim();
    final body = _plain(a['body'] as String? ?? '');
    final urgency = a['urgency'] as int? ?? 1;
    final timeout = a['timeout'] as int? ?? -1;
    final raw = (a['actions'] as List?)?.cast<String>() ?? const [];

    final app = _findApp(entry, appName);
    final image = _image(a['image'] as String? ?? '') ?? _image(a['icon'] as String? ?? '') ?? app?.iconPath;
    final actions = <(String, String)>[];
    String? defaultAction;
    for (var i = 0; i + 1 < raw.length; i += 2) {
      if (raw[i] == 'default') {
        defaultAction = raw[i];
      } else if (raw[i + 1].trim().isNotEmpty) {
        actions.add((raw[i], raw[i + 1]));
      }
    }

    final previous = _live[id];
    late final Toast t;
    t = Toast(
      _os.nextToastId(),
      summary.isEmpty ? (app?.name ?? appName) : summary,
      body,
      Icons.notifications_none,
      app: app?.name ?? (appName.isEmpty ? null : appName),
      image: image,
      actions: actions.take(3).toList(),
      ext: id,
      sticky: urgency >= 2 || timeout == 0,
      onTap: (key) {
        if (key == 'default' && defaultAction == null) {
          _focusApp(app, appName);
        } else {
          _invoke('action', {'id': id, 'key': key});
        }
      },
      onClose: (reason) {
        if (identical(_live[id], t)) _live.remove(id);
        if (reason == 1) return; // expired: it stays in the list; the app isn't told
        _invoke('closed', {'id': id, 'reason': reason});
        final img = a['image'] as String? ?? '';
        if (img.isNotEmpty) _invoke('forget', {'path': img});
      },
    );
    _live[id] = t;
    final d = timeout > 0 ? Duration(milliseconds: timeout.clamp(2000, 30000)) : const Duration(seconds: 6);
    _os.show(t, sound: urgency == 0 ? null : 'notify', duration: d, replaces: previous);
  }

  LinuxApp? _findApp(String entry, String name) {
    final apps = _os.apps;
    if (entry.isNotEmpty) {
      final byId = apps.linuxById(entry) ?? apps.linuxById(entry.replaceFirst(RegExp(r'\.desktop$'), ''));
      if (byId != null) return byId;
      // ATL apps: GLib names the application id; the launcher entry is atl.<package>
      final atl = apps.linuxById('atl.$entry');
      if (atl != null) return atl;
    }
    if (name.isNotEmpty) return apps.matchWindow(name, name);
    return null;
  }

  String? _image(String s) {
    if (s.isEmpty) return null;
    if (s.startsWith('file://')) s = Uri.parse(s).toFilePath();
    if (s.startsWith('/')) {
      return File(s).existsSync() ? s : null;
    }
    return AppRegistry.resolveIcon(s);
  }

  /// Bodies may carry a little markup (<b>, <i>, <a>, &amp;).
  String _plain(String s) => s
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&#39;', "'")
      .replaceAll('&amp;', '&')
      .trim();

  void _focusApp(LinuxApp? app, String name) {
    final wm = _os.wm;
    for (final w in wm.windows.reversed) {
      if (!w.isX11) continue;
      if ((app != null && w.linuxAppId == app.id) ||
          (name.isNotEmpty && (w.wmClass?.toLowerCase() == name.toLowerCase() || w.title == name))) {
        wm.focus(w);
        return;
      }
    }
  }
}
