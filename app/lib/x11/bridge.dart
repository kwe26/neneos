import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../core/apps.dart';
import '../core/hotkeys.dart';
import '../core/os.dart';
import '../shell/shell.dart' show ToastLayer;
import '../shell/taskbar.dart' show kTaskbarHeight;
import '../wm/wm.dart';

enum StepStatus { pending, running, done, failed }

class SetupStep {
  SetupStep(this.label);
  final String label;
  StepStatus status = StepStatus.pending;
  String detail = '';
}

/// NeneLinuxSystem: the Dart half of the X11 pathway. The native half
/// (linux/runner/nene_x11.cc) becomes the X window manager; every Linux
/// window is "relayed" into a NeneOS window frame drawn by Flutter, and the
/// real X window is kept glued to the frame's client area.
class X11Bridge extends ChangeNotifier {
  X11Bridge(this.os);
  final NeneOS os;

  static const _ch = MethodChannel('nene/x11');

  bool enabled = false;
  bool busy = false;
  String? error;
  String display = Platform.environment['DISPLAY'] ?? '';
  Size screen = Size.zero;
  int adopted = 0;
  List<SetupStep> steps = [];
  final Map<int, String> processes = {}; // pid -> app name we launched
  int? _focusedXid;
  double dpr = 1;

  void init() {
    _ch.setMethodCallHandler(_onCall);
    os.wm.onFocus = _onWmFocus;
    os.wm.onCloseX11 = (w) => _invoke('close', {'id': w.xid});
  }

  Future<dynamic> _invoke(String method, [Map<String, Object?>? args]) async {
    try {
      return await _ch.invokeMethod<dynamic>(method, args);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Iterable<WinEntry> get windows => os.wm.windows.where((w) => w.isX11);

  // ---------------------------------------------------------------- lifecycle

  Future<bool> enable() async {
    if (enabled || busy) return enabled;
    busy = true;
    error = null;
    steps = [
      SetupStep('Connecting to the X11 display server'),
      SetupStep('Starting the NeneLinuxSystem window manager'),
      SetupStep('Registering EWMH / ICCCM properties'),
      SetupStep('Scanning Linux desktop applications'),
      SetupStep('Opening the X11 pathway'),
    ];
    notifyListeners();

    Future<bool> step(int i, Future<String> Function() body) async {
      steps[i].status = StepStatus.running;
      notifyListeners();
      await Future<void>.delayed(const Duration(milliseconds: 180));
      try {
        steps[i].detail = await body();
        steps[i].status = StepStatus.done;
        notifyListeners();
        return true;
      } catch (e) {
        steps[i]
          ..status = StepStatus.failed
          ..detail = e.toString().replaceFirst('Exception: ', '');
        error = steps[i].detail;
        busy = false;
        notifyListeners();
        return false;
      }
    }

    if (!await step(0, () async {
      display = Platform.environment['DISPLAY'] ?? '';
      if (display.isEmpty) throw Exception('DISPLAY is not set: the shell is not running on X11.');
      return 'Display $display';
    })) {
      return false;
    }

    if (!await step(1, () async {
      final r = await _invoke('enable');
      if (r == null) throw Exception('The native X11 bridge is not available in this build.');
      final m = Map<String, dynamic>.from(r as Map);
      if (m['ok'] != true) throw Exception(m['error'] ?? 'Unknown error');
      screen = Size((m['width'] as int).toDouble(), (m['height'] as int).toDouble());
      adopted = m['adopted'] as int? ?? 0;
      return 'Managing ${m['display']} (${screen.width.toInt()}×${screen.height.toInt()})'
          '${adopted > 0 ? ', adopted $adopted window(s)' : ''}';
    })) {
      return false;
    }

    await step(2, () async => '_NET_WM_NAME, _NET_WM_ICON, _NET_ACTIVE_WINDOW, WM_DELETE_WINDOW');
    await step(3, () async => '${await os.apps.scanLinux()} applications found');
    await step(4, () async {
      enabled = true;
      return 'Linux windows now open as NeneOS windows';
    });
    busy = false;
    notifyListeners();
    os.wm.touch();
    return true;
  }

  Future<void> disable() async {
    if (!enabled) return;
    if (os.sys.killLinuxAppsOnDisable) {
      for (final w in windows.toList()) {
        await _invoke('close', {'id': w.xid});
      }
      await Future<void>.delayed(const Duration(milliseconds: 700));
      for (final pid in processes.keys.toList()) {
        Process.killPid(pid);
      }
      processes.clear();
    }
    await _invoke('disable');
    for (final w in windows.toList()) {
      os.wm.remove(w);
    }
    enabled = false;
    _focusedXid = null;
    steps = [];
    notifyListeners();
    os.wm.touch();
  }

  Future<Map<String, dynamic>?> info() async {
    final r = await _invoke('info');
    return r == null ? null : Map<String, dynamic>.from(r as Map);
  }

  // ---------------------------------------------------------------- native -> dart

  Future<dynamic> _onCall(MethodCall call) async {
    if (call.method != 'event') return null;
    final a = Map<String, dynamic>.from(call.arguments as Map);
    final xid = a['id'] as int;
    final type = a['type'] as String;
    if (type == 'mapped') {
      await _mapped(xid, a);
      return null;
    }
    final w = os.wm.byXid(xid);
    if (w == null) return null;
    switch (type) {
      case 'unmapped':
        os.wm.remove(w);
        if (_focusedXid == xid) _focusedXid = null;
      case 'title':
        final t = a['title'] as String? ?? '';
        if (t.isNotEmpty && !_isTag(t)) {
          w.title = t;
          if (w.linuxAppId == null && (w.wmClass ?? '').startsWith('waydroid')) {
            w.linuxAppId = os.apps.matchWindow(w.wmClass, w.wmInstance, title: t)?.id;
          }
          os.wm.touch();
        }
      case 'class':
        w.wmClass = a['wmClass'] as String?;
        w.wmInstance = a['wmInstance'] as String?;
        final la = await _matchApp(w.wmClass, w.wmInstance, w.title);
        if (la != null) {
          w.linuxAppId = la.id;
          if (_isTag(w.title)) w.title = la.name;
        }
        os.wm.touch();
      case 'icon':
        w.xIcon = await _decode(a['icon']);
        os.wm.touch();
      case 'clicked':
        os.wm.focus(w, fromNative: true);
        _focusedXid = xid;
      case 'activate':
        os.wm.focus(w);
      case 'minimize':
        os.wm.minimize(w);
      case 'maximize':
        final action = a['action'] as int? ?? 2;
        final isMax = w.state == WinState.maximized;
        if (action == 2 || (action == 1) != isMax) os.wm.toggleMaximize(w);
      case 'configure':
        w.xClientSize = Size((a['w'] as int).toDouble(), (a['h'] as int).toDouble());
        if (w.state == WinState.normal) {
          final cw = (a['w'] as int) / dpr, ch = (a['h'] as int) / dpr;
          // the frame pads the client (kX11Pad): size the frame around it,
          // or a client that resizes itself would shrink step by step
          final r = Rect.fromLTWH(w.rect.left, w.rect.top, math.max(cw + kX11Pad.horizontal, w.minSize.width),
              math.max(ch + kTitleBarHeight + kX11Pad.bottom, w.minSize.height));
          if ((r.width - w.rect.width).abs() > 1 || (r.height - w.rect.height).abs() > 1) {
            w.rect = r;
            os.wm.touch();
          }
        }
    }
    return null;
  }

  /// nene-droidwm names a new window with a temporary tag to find it.
  static bool _isTag(String t) => t.startsWith('nene-droidwm-');

  /// Inset of an X11 client inside its (non-maximized) frame: resize handles.
  static const kX11Pad = EdgeInsets.fromLTRB(4, 0, 4, 4);

  static const kX11MinFrameWidth = 280.0;
  static const kX11MinClientHeight = 120.0;

  /// The launcher entry of a window. Android windows may open before the
  /// shell has scanned Waydroid's entry (or its icon file): rescan for those.
  Future<LinuxApp?> _matchApp(String? wmClass, String? wmInstance, String? title) async {
    var la = os.apps.matchWindow(wmClass, wmInstance, title: title);
    if (!(wmClass ?? '').startsWith('waydroid')) return la;
    if (la == null || (la.iconPath == null && (la.iconName ?? '').startsWith('/'))) {
      await os.apps.scanLinux();
      la = os.apps.matchWindow(wmClass, wmInstance, title: title) ?? la;
    }
    return la;
  }

  Future<void> _mapped(int xid, Map<String, dynamic> a) async {
    if (os.wm.byXid(xid) != null) return;
    final la = os.apps.matchWindow(a['wmClass'] as String?, a['wmInstance'] as String?,
        title: a['title'] as String?);
    var rawTitle = a['title'] as String? ?? '';
    if (_isTag(rawTitle)) rawTitle = '';
    final title = rawTitle.isNotEmpty ? rawTitle : (la?.name ?? (a['wmClass'] as String?) ?? 'Linux app');
    final cw = ((a['w'] as int?) ?? 640) / dpr;
    final ch = ((a['h'] as int?) ?? 480) / dpr;
    // The frame needs room for its icon, title, X11 badge and caption buttons,
    // even around tiny clients such as xeyes (150x100).
    final minW = math.max(kX11MinFrameWidth, ((a['minW'] as int?) ?? 0) / dpr);
    final minH = math.max(kX11MinClientHeight, ((a['minH'] as int?) ?? 0) / dpr) + kTitleBarHeight;
    final w = os.wm.open(
      appId: 'x11',
      title: title,
      size: Size(math.max(cw + kX11Pad.horizontal, minW), ch + kTitleBarHeight + kX11Pad.bottom),
      minSize: Size(minW, minH),
      xid: xid,
      linuxAppId: la?.id,
    );
    w.wmClass = a['wmClass'] as String?;
    w.wmInstance = a['wmInstance'] as String?;
    w.xShown = true; // native maps it visible on first placement
    _focusedXid = xid;
    if (la == null && w.isAndroid) {
      final m = await _matchApp(w.wmClass, w.wmInstance, rawTitle);
      if (m != null && os.wm.byXid(xid) == w) {
        w.linuxAppId = m.id;
        if (rawTitle.isEmpty) w.title = m.name;
        os.wm.touch();
      }
    }
    if (a['icon'] != null) {
      w.xIcon = await _decode(a['icon']);
      os.wm.touch();
    }
  }

  Future<ui.Image?> _decode(Object? icon) async {
    if (icon is! Map) return null;
    final w = icon['w'] as int, h = icon['h'] as int;
    final px = icon['pixels'] as Uint8List;
    if (w <= 0 || h <= 0 || px.length < w * h * 4) return null;
    final c = Completer<ui.Image>();
    ui.decodeImageFromPixels(px, w, h, ui.PixelFormat.rgba8888, c.complete);
    return c.future;
  }

  // ---------------------------------------------------------------- focus

  void _onWmFocus(WinEntry w) {
    if (!enabled) return;
    if (w.isX11) {
      if (w.xShown) {
        _invoke('focus', {'id': w.xid});
        _focusedXid = w.xid;
      }
    } else {
      focusShell();
    }
  }

  void focusShell() {
    if (!enabled || _focusedXid == null) return;
    _focusedXid = null;
    _invoke('focusShell');
  }

  /// Any click on Flutter-drawn UI: keyboard goes back to the shell unless
  /// the click activated an X11 window's frame.
  void shellPointerDown() {
    if (!enabled || _focusedXid == null) return;
    scheduleMicrotask(() {
      final a = os.wm.active;
      if (a == null || !a.isX11 || a.minimized) focusShell();
    });
  }

  // ---------------------------------------------------------------- geometry sync

  /// Called after every shell frame: glue each X window to its frame's client
  /// area, and move it out of the way when Flutter UI must be drawn above it.
  void sync(BuildContext context) {
    if (!enabled) return;
    dpr = View.of(context).devicePixelRatio;
    final wins = os.wm.windows;
    final overlay = os.overlayActive;
    // a volume/brightness flyout is drawn by Flutter: X windows under it
    // step aside (their snapshot shows) while it is up
    Rect? flyout;
    if (HotKeys.I.flyout.value != null) {
      final scr = MediaQuery.sizeOf(context);
      final k = (os.prefs.uiScale > 0 ? os.prefs.uiScale : 1.0);
      final fw = FlyoutLayer.size.width / k, fh = FlyoutLayer.size.height / k;
      flyout = Rect.fromLTWH((scr.width - fw) / 2, scr.height - kTaskbarHeight - 20 - fh, fw, fh).inflate(8);
    }
    // toasts too (global coordinates, compared with each X window's box)
    Rect? toasts;
    if (os.toasts.isNotEmpty) {
      final tb = ToastLayer.boxKey.currentContext?.findRenderObject();
      if (tb is RenderBox && tb.attached && tb.hasSize && tb.size.height > 0) {
        toasts = (tb.localToGlobal(Offset.zero) & tb.size).inflate(6);
      }
    }
    for (var i = 0; i < wins.length; i++) {
      final w = wins[i];
      if (!w.isX11) continue;
      var visible = !w.minimized && !overlay && !w.interacting && !(flyout?.overlaps(w.rect) ?? false);
      if (visible) {
        // X clients sit above the whole Flutter surface, so a live X window
        // would paint over anything stacked above it, including another X11
        // window's frame. Any higher window that overlaps parks it (its
        // snapshot is drawn instead); only unobstructed X windows stay live.
        for (var j = i + 1; j < wins.length; j++) {
          final o = wins[j];
          if (!o.minimized && o.rect.overlaps(w.rect)) {
            visible = false;
            break;
          }
        }
      }
      final box = w.contentKey.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final tl = box.localToGlobal(Offset.zero);
      if (visible && toasts != null && (tl & box.size).overlaps(toasts)) visible = false;
      final phys = Rect.fromLTWH((tl.dx * dpr).roundToDouble(), (tl.dy * dpr).roundToDouble(),
          (box.size.width * dpr).roundToDouble(), (box.size.height * dpr).roundToDouble());

      if (!visible && w.xShown) {
        w.xShown = false;
        if (w.interacting) {
          // moving/resizing: park immediately, no snapshot round-trip
          _invoke('show', {'id': w.xid, 'visible': false});
        } else {
          _hide(w);
        }
      }
      // While the user drags, don't reconfigure the client on every pointer
      // event; it gets its final geometry once, when the gesture ends.
      if (w.interacting) continue;
      if (w.xSentRect != phys && !w.minimized) {
        w.xSentRect = phys;
        if (w.isWaydroid) _resizeAndroid(w, phys.size);
        _invoke('place', {
          'id': w.xid,
          'x': phys.left.toInt(),
          'y': phys.top.toInt(),
          'w': math.max(1, phys.width.toInt()),
          'h': math.max(1, phys.height.toInt()),
        });
      }
      if (visible && !w.xShown) {
        w.xShown = true;
        _invoke('show', {'id': w.xid, 'visible': true});
        if (os.wm.activeId == w.id) {
          _invoke('focus', {'id': w.xid});
          _focusedXid = w.xid;
        }
      }
    }
    if (overlay) focusShell();
  }

  /// Android apps are resized by Android (their task), not by a configure:
  /// when the frame settles at a new size, ask Android for it.
  void _resizeAndroid(WinEntry w, Size phys) {
    if (!w.userResized) return;
    w.userResized = false;
    final c = w.xClientSize;
    if (c != null && (c.width - phys.width).abs() <= 24 && (c.height - phys.height).abs() <= 24) return;
    final pkg = (w.wmClass ?? '').replaceFirst('waydroid.', '');
    if (pkg.isEmpty || pkg == w.wmClass) return;
    w.xClientSize = phys; // requested; the app's next configure confirms it
    os.android.resizeTask(pkg, phys.width.round(), phys.height.round());
  }

  Future<void> _hide(WinEntry w) async {
    if (os.sys.x11Snapshots) {
      final r = await _invoke('snapshot', {'id': w.xid});
      if (r is Map) {
        final img = await _decode(r);
        if (img != null) {
          w.snapshot = img;
          os.wm.touch();
        }
      }
    }
    if (!w.xShown) _invoke('show', {'id': w.xid, 'visible': false});
  }

  void kill(WinEntry w) => _invoke('kill', {'id': w.xid});
}
