import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/os.dart';
import '../shell/widgets.dart';
import 'wm.dart';

/// Window chrome for every NeneOS window: title bar, caption buttons,
/// drag/resize, edge snapping and snap layouts.
class WindowFrame extends StatefulWidget {
  const WindowFrame({super.key, required this.entry, required this.child});
  final WinEntry entry;
  final Widget child;

  @override
  State<WindowFrame> createState() => _WindowFrameState();
}

class _WindowFrameState extends State<WindowFrame> {
  Offset _grab = Offset.zero;
  bool _dragging = false;

  WinEntry get w => widget.entry;
  NeneOS get os => NeneOS.I;
  WindowManager get wm => os.wm;

  // ---------------------------------------------------------------- dragging

  void _dragStart(DragStartDetails d) {
    if (w.state != WinState.normal) wm.unsnapForDrag(w, d.globalPosition);
    _grab = d.globalPosition - w.rect.topLeft;
    _dragging = true;
    _beginInteraction();
    wm.focus(w);
  }

  /// While an X11 window is moved/resized its client is parked off-screen and
  /// the frame shows the app icon; it is placed once, when the gesture ends.
  void _beginInteraction() {
    if (!w.isX11 || w.interacting) return;
    w.interacting = true;
    wm.touch();
  }

  void _endInteraction() {
    if (!w.interacting) return;
    w.interacting = false;
    wm.touch();
  }

  void _dragUpdate(DragUpdateDetails d) {
    final p = d.globalPosition;
    wm.move(w, p - _grab);
    if (!os.prefs.snapEnabled || !os.prefs.snapEdgeDrag) return;
    final size = wm.desktop;
    const edge = 6.0, corner = 80.0;
    SnapZone? z;
    if (p.dy <= edge) {
      z = p.dx < corner
          ? SnapZone.topLeft
          : (p.dx > size.width - corner
                ? SnapZone.topRight
                : SnapZone.maximize);
    } else if (p.dx <= edge) {
      z = p.dy < corner
          ? SnapZone.topLeft
          : (p.dy > size.height - corner ? SnapZone.bottomLeft : SnapZone.left);
    } else if (p.dx >= size.width - edge) {
      z = p.dy < corner
          ? SnapZone.topRight
          : (p.dy > size.height - corner
                ? SnapZone.bottomRight
                : SnapZone.right);
    }
    wm.setPreview(z);
  }

  void _dragEnd([DragEndDetails? _]) {
    _dragging = false;
    _endInteraction();
    final z = wm.preview;
    wm.setPreview(null);
    if (z != null) wm.snap(w, z, offerAssist: os.prefs.snapAssist);
  }

  // ---------------------------------------------------------------- resizing

  Widget _handle(Alignment a, MouseCursor cursor) {
    // Fully inside the frame: a Stack doesn't hit-test outside its bounds.
    const t = 6.0;
    final horizontal = a.x != 0, vertical = a.y != 0;
    return Positioned(
      left: a.x > 0 ? null : (a.x < 0 ? 0 : t),
      right: a.x < 0 ? null : (a.x > 0 ? 0 : t),
      top: a.y > 0 ? null : (a.y < 0 ? 0 : t),
      bottom: a.y < 0 ? null : (a.y > 0 ? 0 : t),
      width: horizontal ? t * (vertical ? 2 : 1) : null,
      height: vertical ? t * (horizontal ? 2 : 1) : null,
      child: MouseRegion(
        cursor: cursor,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (_) {
            _beginInteraction();
            wm.focus(w);
          },
          onPanEnd: (_) {
            w.userResized = true;
            _endInteraction();
          },
          onPanCancel: _endInteraction,
          onPanUpdate: (d) {
            var r = w.rect;
            final dx = d.delta.dx, dy = d.delta.dy;
            r = Rect.fromLTRB(
              a.x < 0 ? r.left + dx : r.left,
              a.y < 0 ? r.top + dy : r.top,
              a.x > 0 ? r.right + dx : r.right,
              a.y > 0 ? r.bottom + dy : r.bottom,
            );
            if (r.top < 0) r = Rect.fromLTRB(r.left, 0, r.right, r.bottom);
            wm.resize(w, r);
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final active = wm.activeId == w.id;
    final maximized = w.state == WinState.maximized;
    final radius = (maximized || !os.prefs.roundedCorners) ? 0.0 : 10.0;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final titleBg = dark ? const Color(0xFF221D2B) : const Color(0xFFF1ECF4);
    final bodyBg = dark ? const Color(0xFF17141D) : Colors.white;

    final frame = Container(
      decoration: BoxDecoration(
        color: bodyBg,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: active
              ? scheme.primary.withValues(alpha: 0.55)
              : scheme.outlineVariant.withValues(alpha: 0.6),
        ),
        boxShadow: os.prefs.windowShadows && !maximized
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: active ? 0.45 : 0.25),
                  blurRadius: active ? 28 : 14,
                  offset: const Offset(0, 8),
                ),
              ]
            : null,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Column(
          children: [
            _TitleBar(
              entry: w,
              active: active,
              background: titleBg,
              onDragStart: _dragStart,
              onDragUpdate: _dragUpdate,
              onDragEnd: _dragEnd,
            ),
            Expanded(child: RepaintBoundary(child: widget.child)),
          ],
        ),
      ),
    );

    final resizable = !maximized;
    // Keyboard follows the active window (unless a launcher/menu is on top).
    if (active && !os.overlayActive && !w.focusScope.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && wm.activeId == w.id && !os.overlayActive)
          w.focusScope.requestFocus();
      });
    }
    return Listener(
      onPointerDown: (_) {
        if (wm.activeId != w.id || wm.windows.last != w) wm.focus(w);
      },
      onPointerUp: (_) {
        if (_dragging) _dragEnd();
      },
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: FocusScope(node: w.focusScope, child: frame),
          ),
          if (resizable) ...[
            _handle(Alignment.centerLeft, SystemMouseCursors.resizeLeftRight),
            _handle(Alignment.centerRight, SystemMouseCursors.resizeLeftRight),
            _handle(Alignment.topCenter, SystemMouseCursors.resizeUpDown),
            _handle(Alignment.bottomCenter, SystemMouseCursors.resizeUpDown),
            _handle(
              Alignment.topLeft,
              SystemMouseCursors.resizeUpLeftDownRight,
            ),
            _handle(
              Alignment.bottomRight,
              SystemMouseCursors.resizeUpLeftDownRight,
            ),
            _handle(
              Alignment.topRight,
              SystemMouseCursors.resizeUpRightDownLeft,
            ),
            _handle(
              Alignment.bottomLeft,
              SystemMouseCursors.resizeUpRightDownLeft,
            ),
          ],
        ],
      ),
    );
  }
}

class _TitleBar extends StatelessWidget {
  const _TitleBar({
    required this.entry,
    required this.active,
    required this.background,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
  });

  final WinEntry entry;
  final bool active;
  final Color background;
  bool get _isAndroid => entry.isAndroid;
  final GestureDragStartCallback onDragStart;
  final GestureDragUpdateCallback onDragUpdate;
  final GestureDragEndCallback onDragEnd;

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    final wm = os.wm;
    final theme = Theme.of(context);
    final fg = theme.colorScheme.onSurface.withValues(
      alpha: active ? 0.95 : 0.55,
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: onDragStart,
      onPanUpdate: onDragUpdate,
      onPanEnd: onDragEnd,
      onDoubleTap: () => wm.toggleMaximize(entry),
      child: Container(
        height: kTitleBarHeight,
        color: background,
        padding: const EdgeInsets.only(left: 12),
        child: Row(
          children: [
            if (entry.isAtl)
              // Android's Back (ATL's own title bar is off; atl-run: SIGUSR1)
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: IconButton(
                  tooltip: 'Back (Alt+Left)',
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(width: 28, height: 28),
                  icon: Icon(Icons.arrow_back, color: fg),
                  onPressed: () {
                    final pkg = entry.atlPackage;
                    if (pkg != null) os.atl.back(pkg);
                  },
                ),
              ),
            WindowIcon(entry, size: 18),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                os.prefs.showWindowIds
                    ? '${entry.title}  #${entry.id}${entry.isX11 ? ' (x:${entry.xid})' : ''}'
                    : entry.title,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: fg,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            if (entry.isX11)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Tooltip(
                  message: entry.isAtl
                      ? 'Android app (Android Translation Layer)'
                      : _isAndroid
                      ? 'Android app (Waydroid container)'
                      : 'Linux app relayed by NeneLinuxSystem',
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primary.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      _isAndroid ? 'Android' : 'X11',
                      style: TextStyle(
                        fontSize: 10,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                ),
              ),
            _CaptionButton(
              icon: Icons.remove,
              tooltip: 'Minimize',
              onTap: () => wm.minimize(entry),
            ),
            _MaximizeButton(entry: entry),
            _CaptionButton(
              icon: Icons.close,
              tooltip: 'Close',
              danger: true,
              onTap: () => wm.close(entry),
            ),
          ],
        ),
      ),
    );
  }
}

class _CaptionButton extends StatefulWidget {
  const _CaptionButton({
    required this.icon,
    required this.onTap,
    this.danger = false,
    this.tooltip,
  });
  final IconData icon;
  final VoidCallback onTap;
  final bool danger;
  final String? tooltip;

  @override
  State<_CaptionButton> createState() => _CaptionButtonState();
}

class _CaptionButtonState extends State<_CaptionButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = _hover
        ? (widget.danger
              ? const Color(0xFFE5484D)
              : scheme.onSurface.withValues(alpha: 0.08))
        : null;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          width: 46,
          height: kTitleBarHeight,
          color: bg ?? Colors.transparent,
          child: Icon(
            widget.icon,
            size: 16,
            color: _hover && widget.danger
                ? Colors.white
                : scheme.onSurface.withValues(alpha: 0.8),
          ),
        ),
      ),
    );
  }
}

/// Maximize button; hovering it opens the snap layout flyout.
class _MaximizeButton extends StatefulWidget {
  const _MaximizeButton({required this.entry});
  final WinEntry entry;

  @override
  State<_MaximizeButton> createState() => _MaximizeButtonState();
}

class _MaximizeButtonState extends State<_MaximizeButton> {
  Timer? _hoverTimer;
  Timer? _closeTimer;
  OverlayEntry? _flyout;
  final _link = LayerLink();
  bool _hover = false;

  void _show() {
    if (_flyout != null ||
        !NeneOS.I.prefs.snapEnabled ||
        !NeneOS.I.prefs.snapLayoutsOnHover)
      return;
    final os = NeneOS.I;
    os.popupRoutes++;
    os.wm.touch();
    _flyout = OverlayEntry(
      builder: (_) => Positioned(
        width: 290,
        child: CompositedTransformFollower(
          link: _link,
          targetAnchor: Alignment.bottomCenter,
          followerAnchor: Alignment.topCenter,
          offset: const Offset(-60, 4),
          child: MouseRegion(
            onEnter: (_) => _closeTimer?.cancel(),
            onExit: (_) => _scheduleClose(),
            child: _SnapLayoutFlyout(
              entry: widget.entry,
              onPick: (zone, layout) {
                _hide();
                os.wm.snap(
                  widget.entry,
                  zone,
                  layout: layout,
                  offerAssist: os.prefs.snapAssist,
                );
              },
            ),
          ),
        ),
      ),
    );
    Overlay.of(context).insert(_flyout!);
  }

  void _scheduleClose() {
    _closeTimer?.cancel();
    _closeTimer = Timer(const Duration(milliseconds: 250), _hide);
  }

  void _hide() {
    _hoverTimer?.cancel();
    _closeTimer?.cancel();
    if (_flyout == null) return;
    _flyout!.remove();
    _flyout = null;
    final os = NeneOS.I;
    os.popupRoutes = (os.popupRoutes - 1).clamp(0, 1000);
    os.wm.touch();
  }

  @override
  void dispose() {
    _hide();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final max = widget.entry.state == WinState.maximized;
    return CompositedTransformTarget(
      link: _link,
      child: MouseRegion(
        onEnter: (_) {
          setState(() => _hover = true);
          _closeTimer?.cancel();
          _hoverTimer = Timer(const Duration(milliseconds: 420), _show);
        },
        onExit: (_) {
          setState(() => _hover = false);
          _hoverTimer?.cancel();
          _scheduleClose();
        },
        child: GestureDetector(
          onTap: () {
            _hide();
            NeneOS.I.wm.toggleMaximize(widget.entry);
          },
          child: Tooltip(
            message: max ? 'Restore' : 'Maximize',
            waitDuration: const Duration(seconds: 2),
            child: Container(
              width: 46,
              height: kTitleBarHeight,
              color: _hover
                  ? scheme.onSurface.withValues(alpha: 0.08)
                  : Colors.transparent,
              child: Icon(
                max ? Icons.filter_none : Icons.crop_square,
                size: max ? 13 : 15,
                color: scheme.onSurface.withValues(alpha: 0.8),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SnapLayoutFlyout extends StatelessWidget {
  const _SnapLayoutFlyout({required this.entry, required this.onPick});
  final WinEntry entry;
  final void Function(SnapZone zone, List<SnapZone> layout) onPick;

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: GlassPanel(
        radius: 12,
        opacity: 0.97,
        padding: const EdgeInsets.all(10),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final layout in snapLayouts)
              _LayoutTile(layout: layout, onPick: onPick),
          ],
        ),
      ),
    );
  }
}

class _LayoutTile extends StatelessWidget {
  const _LayoutTile({required this.layout, required this.onPick});
  final List<SnapZone> layout;
  final void Function(SnapZone zone, List<SnapZone> layout) onPick;

  @override
  Widget build(BuildContext context) {
    const w = 84.0, h = 52.0;
    return Container(
      width: w,
      height: h,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: LayoutBuilder(
        builder: (context, c) => Stack(
          children: [
            for (final z in layout)
              Positioned.fromRect(
                rect: z.rectIn(c.biggest).deflate(1.5),
                child: _ZoneCell(onTap: () => onPick(z, layout)),
              ),
          ],
        ),
      ),
    );
  }
}

class _ZoneCell extends StatefulWidget {
  const _ZoneCell({required this.onTap});
  final VoidCallback onTap;

  @override
  State<_ZoneCell> createState() => _ZoneCellState();
}

class _ZoneCellState extends State<_ZoneCell> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          decoration: BoxDecoration(
            color: _hover
                ? scheme.primary
                : scheme.onSurface.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(3),
          ),
        ),
      ),
    );
  }
}

/// Client area of a relayed X11 window. The real X window sits exactly on top
/// of this box; when Flutter UI must be drawn above it, the X window is parked
/// and its last snapshot (or the app logo) is shown here instead.
class X11Surface extends StatelessWidget {
  const X11Surface({super.key, required this.entry});
  final WinEntry entry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: entry.contentKey,
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (entry.interacting)
            _MovePlaceholder(entry: entry)
          else ...[
            if (entry.snapshot != null && !entry.xShown)
              RawImage(
                image: entry.snapshot,
                fit: BoxFit.fill,
                alignment: Alignment.topLeft,
              ),
            if (!entry.xShown)
              Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(
                      alpha: entry.snapshot == null ? 0 : 0.45,
                    ),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      WindowIcon(entry, size: 48),
                      const SizedBox(height: 8),
                      Text(
                        entry.closing ? 'Closing…' : entry.title,
                        style: TextStyle(
                          color: scheme.onSurface.withValues(alpha: 0.85),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

/// Shown in an X11 window's frame while it is dragged or resized: the app's
/// icon on a calm backdrop instead of a client that can't keep up.
class _MovePlaceholder extends StatelessWidget {
  const _MovePlaceholder({required this.entry});
  final WinEntry entry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      // solid fill: gradients band badly under software GL in VMs
      decoration: BoxDecoration(color: scheme.surfaceContainerLow),
      child: LayoutBuilder(
        builder: (context, c) {
          final size = (c.biggest.shortestSide * 0.3).clamp(32.0, 96.0);
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: EdgeInsets.all(size * 0.18),
                  decoration: BoxDecoration(
                    color: scheme.surface.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(size * 0.32),
                    boxShadow: const [
                      BoxShadow(
                        color: Colors.black26,
                        blurRadius: 18,
                        offset: Offset(0, 6),
                      ),
                    ],
                  ),
                  child: WindowIcon(entry, size: size),
                ),
                if (c.maxHeight > size + 60) ...[
                  const SizedBox(height: 12),
                  Text(
                    entry.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: scheme.onSurface.withValues(alpha: 0.75),
                      fontSize: 13,
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Keyboard shortcuts handled by the shell itself.
class ShellShortcuts extends StatelessWidget {
  const ShellShortcuts({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.space, meta: true): () =>
            os.toggleLauncher(),
        const SingleActivator(
          LogicalKeyboardKey.space,
          control: true,
          alt: true,
        ): () =>
            os.toggleLauncher(),
        const SingleActivator(LogicalKeyboardKey.keyL, meta: true): () =>
            os.lock(),
        const SingleActivator(
          LogicalKeyboardKey.keyL,
          control: true,
          alt: true,
        ): () =>
            os.lock(),
        const SingleActivator(LogicalKeyboardKey.keyD, meta: true): () =>
            os.wm.minimizeAll(),
        const SingleActivator(LogicalKeyboardKey.escape, control: true, shift: true): () =>
            os.openApp('taskmgr'),
        const SingleActivator(LogicalKeyboardKey.f4, alt: true): () {
          final a = os.wm.active;
          if (a != null) os.wm.close(a);
        },
        const SingleActivator(LogicalKeyboardKey.arrowLeft, meta: true): () {
          final a = os.wm.active;
          if (a != null) os.wm.snap(a, SnapZone.left);
        },
        const SingleActivator(LogicalKeyboardKey.arrowRight, meta: true): () {
          final a = os.wm.active;
          if (a != null) os.wm.snap(a, SnapZone.right);
        },
        const SingleActivator(LogicalKeyboardKey.arrowUp, meta: true): () {
          final a = os.wm.active;
          if (a != null) os.wm.snap(a, SnapZone.maximize, offerAssist: false);
        },
        const SingleActivator(LogicalKeyboardKey.arrowDown, meta: true): () {
          final a = os.wm.active;
          if (a == null) return;
          a.state == WinState.normal ? os.wm.minimize(a) : os.wm.restore(a);
        },
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (os.launcherOpen || os.quickOpen) {
            os.toggleLauncher(false);
            os.toggleQuick(false);
          }
          os.wm.dismissAssist();
        },
      },
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, e) {
          // Super chords are matched by hand: under X11, Super is Mod4 and
          // GTK frequently does not report it as Flutter's `meta` modifier.
          bool isMeta(LogicalKeyboardKey k) =>
              k == LogicalKeyboardKey.metaLeft ||
              k == LogicalKeyboardKey.metaRight ||
              k == LogicalKeyboardKey.superKey;
          final meta = isMeta(e.logicalKey);
          if (e is KeyDownEvent) {
            if (meta) {
              _metaAlone = true;
              return KeyEventResult.ignored;
            }
            final superHeld = HardwareKeyboard.instance.logicalKeysPressed.any(
              isMeta,
            );
            _metaAlone = false;
            if (superHeld) {
              final action = _superChord(os, e.logicalKey);
              if (action != null) {
                action();
                return KeyEventResult.handled;
              }
            }
          } else if (e is KeyUpEvent && meta && _metaAlone) {
            // Tapping Super on its own opens the launcher.
            _metaAlone = false;
            os.toggleLauncher();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: child,
      ),
    );
  }
}

bool _metaAlone = false;

VoidCallback? _superChord(NeneOS os, LogicalKeyboardKey k) {
  final a = os.wm.active;
  if (k == LogicalKeyboardKey.space) return () => os.toggleLauncher();
  if (k == LogicalKeyboardKey.keyL) return os.lock;
  if (k == LogicalKeyboardKey.keyD) return os.wm.minimizeAll;
  if (k == LogicalKeyboardKey.keyA) return () => os.toggleQuick();
  if (k == LogicalKeyboardKey.keyE) return () => os.openApp('terminal');
  if (k == LogicalKeyboardKey.keyI) return () => os.openApp('settings');
  if (a == null) return null;
  if (k == LogicalKeyboardKey.arrowLeft)
    return () => os.wm.snap(a, SnapZone.left);
  if (k == LogicalKeyboardKey.arrowRight)
    return () => os.wm.snap(a, SnapZone.right);
  if (k == LogicalKeyboardKey.arrowUp)
    return () => os.wm.snap(a, SnapZone.maximize, offerAssist: false);
  if (k == LogicalKeyboardKey.arrowDown) {
    return () =>
        a.state == WinState.normal ? os.wm.minimize(a) : os.wm.restore(a);
  }
  return null;
}
