import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

const double kTitleBarHeight = 38;

enum WinState { normal, maximized, snapped }

/// A snap zone as fractions of the desktop work area.
class SnapZone {
  const SnapZone(this.id, this.l, this.t, this.w, this.h);
  final String id;
  final double l, t, w, h;

  Rect rectIn(Size s) => Rect.fromLTWH(l * s.width, t * s.height, w * s.width, h * s.height);
  bool get isMax => l == 0 && t == 0 && w == 1 && h == 1;

  static const maximize = SnapZone('max', 0, 0, 1, 1);
  static const left = SnapZone('left', 0, 0, .5, 1);
  static const right = SnapZone('right', .5, 0, .5, 1);
  static const topLeft = SnapZone('tl', 0, 0, .5, .5);
  static const topRight = SnapZone('tr', .5, 0, .5, .5);
  static const bottomLeft = SnapZone('bl', 0, .5, .5, .5);
  static const bottomRight = SnapZone('br', .5, .5, .5, .5);
}

/// Snap layouts shown when hovering the maximize button.
const snapLayouts = <List<SnapZone>>[
  [SnapZone.left, SnapZone.right],
  [SnapZone('l66', 0, 0, 2 / 3, 1), SnapZone('r33', 2 / 3, 0, 1 / 3, 1)],
  [SnapZone('c1', 0, 0, 1 / 3, 1), SnapZone('c2', 1 / 3, 0, 1 / 3, 1), SnapZone('c3', 2 / 3, 0, 1 / 3, 1)],
  [SnapZone.left, SnapZone.topRight, SnapZone.bottomRight],
  [SnapZone.topLeft, SnapZone.topRight, SnapZone.bottomLeft, SnapZone.bottomRight],
  [SnapZone('w25', 0, 0, .25, 1), SnapZone('w50', .25, 0, .5, 1), SnapZone('w25r', .75, 0, .25, 1)],
];

class WinEntry {
  WinEntry({
    required this.id,
    required this.appId,
    required this.title,
    required this.rect,
    this.minSize = const Size(320, 220),
    this.xid,
    this.linuxAppId,
    this.args,
  });

  final int id;

  /// Launch arguments for built-in apps (e.g. {'path': ...}).
  final Map<String, dynamic>? args;

  /// Being moved/resized by the user: X11 clients are parked meanwhile and
  /// their frame shows the app icon (no per-pixel X reconfigure storm).
  bool interacting = false;
  final String appId; // builtin id or 'x11'
  String title;
  Rect rect;
  Rect? restoreRect;
  WinState state = WinState.normal;
  bool minimized = false;
  SnapZone? zone;
  final Size minSize;
  final DateTime opened = DateTime.now();

  // X11 client data
  final int? xid;
  String? wmClass;
  String? wmInstance;
  String? linuxAppId;
  ui.Image? xIcon;
  ui.Image? snapshot;
  bool xShown = false; // what we last told the native side
  Rect? xSentRect;
  bool closing = false;

  final GlobalKey contentKey = GlobalKey();
  final FocusScopeNode focusScope = FocusScopeNode(debugLabel: 'window');
  bool get isX11 => xid != null;

  /// A Waydroid window (nene-droidwm: WM_CLASS "Waydroid", or "waydroid.<pkg>").
  bool get isWaydroid => wmClass?.toLowerCase().startsWith('waydroid') ?? false;

  /// An Android Translation Layer app (atl-run: WM_CLASS "atl.<package>").
  bool get isAtl => (wmClass?.toLowerCase().startsWith('atl.') ?? false) || (wmInstance?.startsWith('atl.') ?? false);

  /// Package of an ATL app's window.
  String? get atlPackage => isAtl ? (wmInstance?.startsWith('atl.') == true ? wmInstance : wmClass)!.substring(4) : null;

  /// Any Android app's window.
  bool get isAndroid => isWaydroid || isAtl;

  /// Size of the X client as it last reported it (physical pixels).
  Size? xClientSize;

  /// The user resized the window (edge drag, snap, maximize, restore): an
  /// Android app is resized to it. Placement alone never resizes the app.
  bool userResized = false;
}

/// After a snap, offer the remaining zones of the layout to other windows.
class SnapAssist {
  SnapAssist(this.zones, this.exclude);
  final List<SnapZone> zones;
  final Set<int> exclude;
}

class WindowManager extends ChangeNotifier {
  final List<WinEntry> windows = []; // z-order: last is topmost
  int _nextId = 1;
  int? activeId;
  Size desktop = const Size(1280, 720);

  SnapZone? preview; // drag-to-edge preview
  SnapAssist? assist;

  /// Hooks for the X11 bridge.
  void Function(WinEntry w)? onFocus;
  void Function(WinEntry w)? onCloseX11;

  WinEntry? get active {
    for (final w in windows) {
      if (w.id == activeId) return w;
    }
    return null;
  }

  WinEntry? byId(int id) {
    for (final w in windows) {
      if (w.id == id) return w;
    }
    return null;
  }

  WinEntry? byXid(int xid) {
    for (final w in windows) {
      if (w.xid == xid) return w;
    }
    return null;
  }

  Iterable<WinEntry> ofApp(String appId) => windows.where((w) => w.appId == appId);

  WinEntry open({
    required String appId,
    required String title,
    required Size size,
    Size minSize = const Size(320, 220),
    int? xid,
    String? linuxAppId,
    bool focus = true,
    Map<String, dynamic>? args,
  }) {
    final n = windows.where((w) => !w.minimized).length;
    final wSize = Size(math.min(size.width, desktop.width - 40), math.min(size.height, desktop.height - 40));
    var left = (desktop.width - wSize.width) / 2 + (n % 6) * 28 - 70;
    var top = (desktop.height - wSize.height) / 2 + (n % 6) * 28 - 50;
    left = left.clamp(0, math.max(0, desktop.width - wSize.width)).toDouble();
    top = top.clamp(0, math.max(0, desktop.height - wSize.height)).toDouble();
    final w = WinEntry(
      id: _nextId++,
      appId: appId,
      title: title,
      rect: Offset(left, top) & wSize,
      minSize: minSize,
      xid: xid,
      linuxAppId: linuxAppId,
      args: args,
    );
    windows.add(w);
    if (focus) {
      activeId = w.id;
      onFocus?.call(w);
    }
    notifyListeners();
    return w;
  }

  void focus(WinEntry w, {bool fromNative = false}) {
    if (!windows.contains(w)) return;
    w.minimized = false;
    if (windows.last != w) {
      windows.remove(w);
      windows.add(w);
    }
    final changed = activeId != w.id;
    activeId = w.id;
    if (!fromNative) onFocus?.call(w);
    if (changed || !fromNative) notifyListeners();
  }

  void _refocusTop() {
    activeId = null;
    for (final w in windows.reversed) {
      if (!w.minimized) {
        activeId = w.id;
        onFocus?.call(w);
        return;
      }
    }
  }

  void minimize(WinEntry w) {
    w.minimized = true;
    if (activeId == w.id) _refocusTop();
    notifyListeners();
  }

  void minimizeAll() {
    for (final w in windows) {
      w.minimized = true;
    }
    activeId = null;
    notifyListeners();
  }

  /// Taskbar click: focus, or minimize if it is already the active window.
  void toggleFromTaskbar(WinEntry w) {
    if (activeId == w.id && !w.minimized) {
      minimize(w);
    } else {
      focus(w);
    }
  }

  void toggleMaximize(WinEntry w) {
    if (w.state == WinState.maximized) {
      restore(w);
    } else {
      snap(w, SnapZone.maximize, offerAssist: false);
    }
  }

  void restore(WinEntry w) {
    w.userResized = true;
    if (w.restoreRect != null) w.rect = _clampRect(w.restoreRect!);
    w.restoreRect = null;
    w.state = WinState.normal;
    w.zone = null;
    notifyListeners();
  }

  /// Ask a window to close. Flutter windows close immediately; X11 windows
  /// get WM_DELETE_WINDOW and disappear when the client unmaps.
  void close(WinEntry w) {
    if (w.isX11) {
      w.closing = true;
      onCloseX11?.call(w);
      notifyListeners();
      return;
    }
    remove(w);
  }

  void remove(WinEntry w) {
    final wasActive = activeId == w.id;
    windows.remove(w);
    WidgetsBinding.instance.addPostFrameCallback((_) => w.focusScope.dispose());
    assist = null;
    if (wasActive) _refocusTop();
    notifyListeners();
  }

  void closeAll() {
    for (final w in List.of(windows)) {
      close(w);
    }
  }

  void move(WinEntry w, Offset topLeft) {
    final maxX = desktop.width - 80;
    final maxY = desktop.height - 36;
    w.rect = Offset(topLeft.dx.clamp(-w.rect.width + 80, maxX).toDouble(), topLeft.dy.clamp(0, maxY).toDouble()) &
        w.rect.size;
    notifyListeners();
  }

  void resize(WinEntry w, Rect r) {
    var rect = r;
    if (rect.width < w.minSize.width) {
      rect = Rect.fromLTWH(
          r.left == w.rect.left ? r.left : r.right - w.minSize.width, rect.top, w.minSize.width, rect.height);
    }
    if (rect.height < w.minSize.height) {
      rect = Rect.fromLTWH(
          rect.left, r.top == w.rect.top ? r.top : r.bottom - w.minSize.height, rect.width, w.minSize.height);
    }
    if (w.state != WinState.normal) {
      w.state = WinState.normal;
      w.zone = null;
      w.restoreRect = null;
    }
    w.rect = rect;
    notifyListeners();
  }

  Rect _clampRect(Rect r) {
    final width = math.min(r.width, desktop.width);
    final height = math.min(r.height, desktop.height);
    final left = r.left.clamp(0, math.max(0, desktop.width - width)).toDouble();
    final top = r.top.clamp(0, math.max(0, desktop.height - height)).toDouble();
    return Rect.fromLTWH(left, top, width, height);
  }

  void snap(WinEntry w, SnapZone zone, {bool offerAssist = true, List<SnapZone>? layout}) {
    w.userResized = true;
    if (w.state == WinState.normal) w.restoreRect = w.rect;
    w.rect = zone.rectIn(desktop);
    w.zone = zone;
    w.state = zone.isMax ? WinState.maximized : WinState.snapped;
    w.minimized = false;
    focus(w);
    assist = null;
    if (offerAssist && !zone.isMax) {
      final remaining = _remainingZones(zone, layout);
      final others = windows.where((o) => o.id != w.id && !o.closing).length;
      if (remaining.isNotEmpty && others > 0) assist = SnapAssist(remaining, {w.id});
    }
    notifyListeners();
  }

  List<SnapZone> _remainingZones(SnapZone z, List<SnapZone>? layout) {
    if (layout != null) return layout.where((x) => x.id != z.id).toList();
    switch (z.id) {
      case 'left':
        return [SnapZone.right];
      case 'right':
        return [SnapZone.left];
      case 'tl':
        return [SnapZone.topRight, SnapZone.bottomLeft, SnapZone.bottomRight];
      case 'tr':
        return [SnapZone.topLeft, SnapZone.bottomLeft, SnapZone.bottomRight];
      case 'bl':
        return [SnapZone.topLeft, SnapZone.topRight, SnapZone.bottomRight];
      case 'br':
        return [SnapZone.topLeft, SnapZone.topRight, SnapZone.bottomLeft];
    }
    return [];
  }

  /// Snap assist pick: put [w] into the first open zone, then continue.
  void assistPick(WinEntry w) {
    final a = assist;
    if (a == null || a.zones.isEmpty) return;
    final zone = a.zones.first;
    if (w.state == WinState.normal) w.restoreRect = w.rect;
    w.rect = zone.rectIn(desktop);
    w.zone = zone;
    w.state = WinState.snapped;
    w.minimized = false;
    focus(w);
    final rest = a.zones.skip(1).toList();
    final ex = {...a.exclude, w.id};
    final others = windows.where((o) => !ex.contains(o.id) && !o.closing).length;
    assist = rest.isNotEmpty && others > 0 ? SnapAssist(rest, ex) : null;
    notifyListeners();
  }

  void dismissAssist() {
    if (assist == null) return;
    assist = null;
    notifyListeners();
  }

  /// Dragging a maximized/snapped window restores it under the pointer.
  void unsnapForDrag(WinEntry w, Offset pointer) {
    if (w.state == WinState.normal) return;
    final size = w.restoreRect?.size ?? Size(desktop.width * .6, desktop.height * .6);
    final fx = ((pointer.dx - w.rect.left) / w.rect.width).clamp(0.0, 1.0);
    w.rect = Offset(pointer.dx - size.width * fx, math.max(0, pointer.dy - 18)) & size;
    w.restoreRect = null;
    w.state = WinState.normal;
    w.zone = null;
    notifyListeners();
  }

  /// Notify listeners after mutating a window from outside (title, icon...).
  void touch() => notifyListeners();

  /// Click on the empty desktop: no active window.
  void deactivate() {
    if (activeId == null) return;
    activeId = null;
    notifyListeners();
  }

  void setPreview(SnapZone? z) {
    if (preview?.id == z?.id) return;
    preview = z;
    notifyListeners();
  }

  /// Keep snapped/maximized windows glued to the work area when it resizes.
  void relayout(Size newDesktop) {
    if (newDesktop == desktop) return;
    desktop = newDesktop;
    for (final w in windows) {
      if (w.zone != null) {
        w.rect = w.zone!.rectIn(desktop);
      } else {
        w.rect = _clampRect(w.rect);
      }
    }
  }
}
