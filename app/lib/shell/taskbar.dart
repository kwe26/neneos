import 'package:material_ui/material_ui.dart';

import '../core/os.dart';
import '../core/system_info.dart';
import '../wm/wm.dart';
import 'network_ui.dart';
import 'widgets.dart';

const double kTaskbarHeight = 64;

/// Taskbar tile size (orb, app slots).
const double kSlotSize = 46;

/// One taskbar slot: a pinned/running built-in app, or one X11 window.
class _Slot {
  _Slot({
    required this.key,
    required this.appId,
    required this.windows,
    this.pinned = false,
  });
  final String key;
  final String appId;
  final List<WinEntry> windows;
  final bool pinned;
}

class Taskbar extends StatelessWidget {
  Taskbar({super.key});

  List<_Slot> _slots(NeneOS os) {
    final slots = <_Slot>[];
    final seen = <String>{};
    for (final id in os.prefs.pinned) {
      if (id.startsWith('linux:')) {
        final la = os.apps.linuxById(id.substring(6));
        final wins = os.wm.windows
            .where((w) => w.isX11 && w.linuxAppId == la?.id)
            .toList();
        slots.add(_Slot(key: id, appId: id, windows: wins, pinned: true));
        seen.addAll(wins.map((w) => 'x${w.id}'));
      } else if (os.apps.get(id) != null) {
        slots.add(
          _Slot(
            key: id,
            appId: id,
            windows: os.wm.ofApp(id).toList(),
            pinned: true,
          ),
        );
      }
      seen.add(id);
    }
    for (final w in List.of(
      os.wm.windows,
    )..sort((a, b) => a.opened.compareTo(b.opened))) {
      if (w.isX11) {
        if (seen.add('x${w.id}'))
          slots.add(_Slot(key: 'x${w.id}', appId: 'x11', windows: [w]));
      } else if (seen.add(w.appId)) {
        slots.add(
          _Slot(
            key: w.appId,
            appId: w.appId,
            windows: os.wm.ofApp(w.appId).toList(),
          ),
        );
      }
    }
    return slots;
  }

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    final slots = _slots(os);
    final apps = Row(
      mainAxisSize: MainAxisSize.min,
      children: [for (final s in slots) _TaskbarButton(slot: s)],
    );
    final centered = os.prefs.taskbarAlign == 'center';
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
      child: GlassPanel(
        radius: 16,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: SizedBox(
          height: kTaskbarHeight - 8,
          child: Stack(
            children: [
              if (centered)
                Center(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [_Orb(), const SizedBox(width: 6), apps],
                  ),
                ),
              Row(
                children: [
                  if (!centered) ...[
                    _Orb(),
                    const SizedBox(width: 6),
                    Flexible(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: apps,
                      ),
                    ),
                  ],
                  const Spacer(),
                  _Tray(),
                  _ShowDesktop(),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The NeneOS orb: opens the launcher.
class _Orb extends StatefulWidget {
  _Orb();

  @override
  State<_Orb> createState() => _OrbState();
}

class _OrbState extends State<_Orb> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    final scheme = Theme.of(context).colorScheme;
    final open = os.launcherOpen;
    return Tooltip(
      message: 'Launcher',
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: () => os.toggleLauncher(),
          child: AnimatedContainer(
            duration: os.anim(140),
            width: 44,
            height: 44,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: SweepGradient(
                colors: [
                  scheme.primary,
                  Color.lerp(scheme.primary, Colors.purpleAccent, 0.6)!,
                  scheme.primary,
                ],
              ),
              boxShadow: _hover || open
                  ? [
                      BoxShadow(
                        color: scheme.primary.withValues(alpha: 0.6),
                        blurRadius: 14,
                      ),
                    ]
                  : null,
            ),
            child: ClipOval(
              child: Image.asset('assets/nene.png', fit: BoxFit.cover),
            ),
          ),
        ),
      ),
    );
  }
}

class _TaskbarButton extends StatefulWidget {
  const _TaskbarButton({required this.slot});
  final _Slot slot;

  @override
  State<_TaskbarButton> createState() => _TaskbarButtonState();
}

class _TaskbarButtonState extends State<_TaskbarButton> {
  bool _hover = false;
  int _cycle = 0;

  String get _title {
    final s = widget.slot;
    if (s.appId == 'x11') return s.windows.first.title;
    if (s.windows.length == 1) return s.windows.first.title;
    return appIdName(s.appId);
  }

  void _tap() {
    final os = NeneOS.I;
    final s = widget.slot;
    if (s.windows.isEmpty) {
      os.openApp(s.appId);
    } else if (s.windows.length == 1) {
      os.wm.toggleFromTaskbar(s.windows.first);
    } else {
      _cycle = (_cycle + 1) % s.windows.length;
      os.wm.focus(s.windows[_cycle]);
    }
  }

  Future<void> _menu(TapDownDetails d) async {
    final os = NeneOS.I;
    final s = widget.slot;
    final pinId = s.appId == 'x11'
        ? (s.windows.first.linuxAppId == null
              ? null
              : 'linux:${s.windows.first.linuxAppId}')
        : s.appId;
    final pinned = pinId != null && os.prefs.pinned.contains(pinId);
    final r = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        d.globalPosition.dx,
        d.globalPosition.dy - 10,
        d.globalPosition.dx,
        0,
      ),
      items: [
        if (s.windows.isNotEmpty) ...[
          for (final w in s.windows)
            PopupMenuItem(
              value: 'focus:${w.id}',
              child: Row(
                children: [
                  WindowIcon(w),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(w.title, overflow: TextOverflow.ellipsis),
                  ),
                ],
              ),
            ),
          const PopupMenuDivider(),
        ],
        if (s.appId != 'x11')
          const PopupMenuItem(value: 'new', child: Text('New window')),
        if (pinId != null)
          PopupMenuItem(
            value: 'pin',
            child: Text(pinned ? 'Unpin from taskbar' : 'Pin to taskbar'),
          ),
        if (s.windows.isNotEmpty)
          PopupMenuItem(
            value: 'close',
            child: Text(
              s.windows.length > 1 ? 'Close all windows' : 'Close window',
            ),
          ),
      ],
    );
    if (r == null) return;
    if (r.startsWith('focus:')) {
      final w = os.wm.byId(int.parse(r.substring(6)));
      if (w != null) os.wm.focus(w);
    } else if (r == 'new') {
      final def = os.apps.get(s.appId);
      if (def != null)
        os.wm.open(
          appId: def.id,
          title: def.name,
          size: def.size,
          minSize: def.minSize,
        );
    } else if (r == 'pin' && pinId != null) {
      os.updatePrefs((p) {
        if (pinned) {
          p.pinned.remove(pinId);
        } else {
          p.pinned.add(pinId);
        }
      });
    } else if (r == 'close') {
      for (final w in s.windows) {
        os.wm.close(w);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    final s = widget.slot;
    final scheme = Theme.of(context).colorScheme;
    final running = s.windows.isNotEmpty;
    final active = s.windows.any((w) => w.id == os.wm.activeId && !w.minimized);
    final icon = s.appId == 'x11'
        ? WindowIcon(s.windows.first, size: 28)
        : AppIdIcon(s.appId, size: 28);
    final labels = os.prefs.taskbarLabels;
    return Tooltip(
      message: _title,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: _tap,
          onSecondaryTapDown: _menu,
          onLongPressStart: (d) =>
              _menu(TapDownDetails(globalPosition: d.globalPosition)),
          child: AnimatedContainer(
            duration: os.anim(120),
            margin: const EdgeInsets.symmetric(horizontal: 2),
            padding: EdgeInsets.symmetric(horizontal: labels ? 10 : 0),
            // A square tile (wider with labels); the icon sits a little high
            // so the running/active indicator has its own row underneath.
            height: kSlotSize,
            constraints: const BoxConstraints(minWidth: kSlotSize),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active
                  ? scheme.primary.withValues(alpha: 0.16)
                  : (_hover
                        ? scheme.onSurface.withValues(alpha: 0.07)
                        : Colors.transparent),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Stack(
              alignment: Alignment.center,
              clipBehavior: Clip.none,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      icon,
                      if (labels) ...[
                        const SizedBox(width: 8),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 120),
                          child: Text(
                            _title,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Positioned(
                  bottom: -3,
                  child: AnimatedContainer(
                    duration: os.anim(160),
                    width: !running ? 0 : (active ? 16 : 6),
                    height: 3,
                    decoration: BoxDecoration(
                      color: active
                          ? scheme.primary
                          : scheme.onSurface.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Tray extends StatelessWidget {
  _Tray();

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    final scheme = Theme.of(context).colorScheme;
    final battery = SystemInfo.batteryPercent;
    final p = os.prefs;
    final iconColor = scheme.onSurface.withValues(alpha: 0.85);
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => os.toggleQuick(),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: os.quickOpen
              ? scheme.primary.withValues(alpha: 0.16)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            if (os.x11.enabled)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Tooltip(
                  message: 'NeneLinuxSystem active',
                  child: Icon(Icons.terminal, size: 16, color: scheme.primary),
                ),
              ),
            if (p.dnd)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Icon(
                  Icons.do_not_disturb_on_outlined,
                  size: 17,
                  color: iconColor,
                ),
              ),
            NetIcon(size: 17, color: iconColor),
            const SizedBox(width: 8),
            Icon(
              p.muted || p.volume == 0
                  ? Icons.volume_off_outlined
                  : (p.volume < 0.5
                        ? Icons.volume_down_outlined
                        : Icons.volume_up_outlined),
              size: 18,
              color: iconColor,
            ),
            if (battery != null) ...[
              const SizedBox(width: 8),
              Icon(Icons.battery_std, size: 17, color: iconColor),
              Text('$battery%', style: const TextStyle(fontSize: 12)),
            ],
            const SizedBox(width: 12),
            ValueListenableBuilder<DateTime>(
              valueListenable: os.clock,
              builder: (context, t, _) => Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    formatTime(t),
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (p.showDate)
                    Text(
                      formatDate(t),
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurface.withValues(alpha: 0.7),
                      ),
                    ),
                ],
              ),
            ),
            if (os.notificationLog.isNotEmpty) ...[
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: scheme.primary,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${os.notificationLog.length}',
                  style: TextStyle(fontSize: 11, color: scheme.onPrimary),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ShowDesktop extends StatelessWidget {
  _ShowDesktop();

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Show desktop',
      child: GestureDetector(
        onTap: () => NeneOS.I.wm.minimizeAll(),
        child: Container(
          width: 8,
          margin: const EdgeInsets.only(left: 6, top: 12, bottom: 12),
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
