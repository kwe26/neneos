import 'dart:io';

import 'package:flutter/scheduler.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../core/os.dart';
import '../core/theme_export.dart';
import '../core/backlight.dart';
import '../core/hotkeys.dart';
import '../core/wallpaper.dart';
import 'desktop.dart';
import '../wm/window_frame.dart';
import '../wm/switcher.dart';
import '../wm/wm.dart';
import '../x11/bridge.dart';
import 'launcher.dart';
import 'login.dart';
import 'oobe.dart';
import 'quick_settings.dart';
import 'switcher.dart';
import 'taskbar.dart';
import 'widgets.dart';

const wallpapers = <String, String>{
  'nene': 'Nene',
  'sakura': 'Sakura',
  'midnight': 'Midnight',
  'aurora': 'Aurora',
  'ocean': 'Ocean',
  'sunset': 'Sunset',
};

String wallpaperAsset(String id, {bool thumb = false, bool blur = false}) =>
    'assets/wallpapers/${wallpapers.containsKey(id) ? id : 'nene'}${thumb ? '_thumb' : blur ? '_blur' : ''}.jpg';

/// UI scale: the user's choice, or automatic from the screen size
/// (100% up to ~1080p/1440p, 150% for 1800p-class, 200% for 4K).
double effectiveUiScale(double pref, Size screen) {
  if (pref > 0) return pref;
  final w = screen.width;
  if (w >= 3200) return 2.0;
  if (w >= 2800) return 1.75;
  if (w >= 2400) return 1.5;
  return 1.0;
}

ThemeData buildTheme(NeneOS os) {
  final p = os.prefs;
  final brightness = p.darkMode ? Brightness.dark : Brightness.light;
  final scheme = ColorScheme.fromSeed(
    seedColor: Color(p.accent),
    brightness: brightness,
    contrastLevel: p.highContrast ? 1.0 : 0.0,
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    brightness: brightness,
    scaffoldBackgroundColor: Colors.transparent,
    visualDensity: VisualDensity.compact,
    scrollbarTheme: ScrollbarThemeData(
      thumbVisibility: WidgetStatePropertyAll(p.alwaysShowScrollbars),
    ),
    tooltipTheme: const TooltipThemeData(
      waitDuration: Duration(milliseconds: 600),
    ),
  );
}

class NeneApp extends StatelessWidget {
  const NeneApp({super.key});

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    return AnimatedBuilder(
      animation: os,
      builder: (context, _) {
        final theme = buildTheme(os);
        // GTK and Wine apps follow the shell's look (written only on change)
        if (os.user != null) {
          ThemeExport.update(
            cs: theme.colorScheme,
            dark: os.prefs.darkMode,
            home: os.userHome,
            kioskHome: Platform.environment['HOME'] ?? os.userHome,
            scale: os.prefs.uiScale > 0 ? os.prefs.uiScale : 1,
          );
        }
        return MaterialApp(
        title: 'NeneOS',
        debugShowCheckedModeBanner: false,
        showPerformanceOverlay: os.prefs.performanceOverlay,
        theme: theme,
        navigatorObservers: [PopupObserver()],
        builder: (context, child) {
          final mq = MediaQuery.of(context);
          final scale = effectiveUiScale(os.prefs.uiScale, mq.size);
          final size = mq.size / scale;
          Widget c = MediaQuery(
            data: mq.copyWith(
              size: size,
              devicePixelRatio: mq.devicePixelRatio * scale,
              textScaler: TextScaler.linear(os.prefs.textScale),
            ),
            child: child!,
          );
          // Display scale: lay the whole shell out at size/scale and draw it
          // scaled up. Hit testing and localToGlobal (used by the X11 bridge)
          // go through the transform, so everything stays consistent.
          if (scale != 1.0) {
            c = ClipRect(
              child: Transform.scale(
                scale: scale,
                alignment: Alignment.topLeft,
                child: OverflowBox(
                  alignment: Alignment.topLeft,
                  minWidth: size.width,
                  maxWidth: size.width,
                  minHeight: size.height,
                  maxHeight: size.height,
                  child: c,
                ),
              ),
            );
          }
          // Night light and software brightness (affect NeneOS UI).
          c = Stack(
            children: [
              Positioned.fill(child: c),
              if (os.prefs.nightLight)
                Positioned.fill(
                  child: IgnorePointer(
                    child: ColoredBox(
                      color: const Color(0xFFFF8A00).withValues(
                        alpha: 0.10 + 0.25 * os.prefs.nightLightStrength,
                      ),
                    ),
                  ),
                ),
              if (os.prefs.brightness < 0.99 && !Backlight.I.available)
                Positioned.fill(
                  child: IgnorePointer(
                    child: ColoredBox(
                      color: Colors.black.withValues(
                        alpha: (1 - os.prefs.brightness) * 0.8,
                      ),
                    ),
                  ),
                ),
              // volume / brightness / Caps Lock … flyouts, above everything
              FlyoutLayer(bottom: (kTaskbarHeight + 20) * scale),
            ],
          );
          return c;
        },
        home: const Shell(),
      );
      },
    );
  }
}

class Shell extends StatelessWidget {
  const Shell({super.key});

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Listener(
        onPointerDown: (_) => os.x11.shellPointerDown(),
        child: ShellShortcuts(
          child: AnimatedBuilder(
            animation: Listenable.merge([os, os.wm, os.x11, os.apps, HotKeys.I.flyout, WindowSwitcher.I]),
            builder: (context, _) {
              SchedulerBinding.instance.addPostFrameCallback((_) {
                if (context.mounted) os.x11.sync(context);
              });
              // MediaQuery, not LayoutBuilder: a LayoutBuilder would not rebuild
              // when only our state (not the constraints) changes.
              final screen = MediaQuery.sizeOf(context);
              {
                final desktop = Size(
                  screen.width,
                  screen.height - kTaskbarHeight,
                );
                os.wm.relayout(desktop);
                return Stack(
                  children: [
                    Positioned.fill(
                      child: RepaintBoundary(
                        child: WallpaperView(id: os.prefs.wallpaper, fit: os.prefs.wallpaperFit),
                      ),
                    ),
                    if (!os.locked) ...[
                      Positioned(
                        left: 0,
                        top: 0,
                        width: desktop.width,
                        height: desktop.height,
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onTap: () {
                            os.wm.deactivate();
                            os.wm.dismissAssist();
                          },
                          child: os.prefs.desktopIcons
                              ? const DesktopIcons()
                              : const SizedBox.expand(),
                        ),
                      ),
                      Positioned(
                        left: 0,
                        top: 0,
                        width: desktop.width,
                        height: desktop.height,
                        child: WindowLayer(),
                      ),
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: kTaskbarHeight,
                        child: Taskbar(),
                      ),
                      if (os.launcherOpen || os.quickOpen)
                        Positioned.fill(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              os.toggleLauncher(false);
                              os.toggleQuick(false);
                            },
                          ),
                        ),
                      LauncherLayer(),
                      QuickSettingsLayer(),
                      ToastLayer(),
                      const SwitcherLayer(),
                    ],
                    if (os.locked) Positioned.fill(child: os.setup ? const SetupScreen() : LoginScreen()),
                  ],
                );
              }
            },
          ),
        ),
      ),
    );
  }
}

class WindowLayer extends StatelessWidget {
  WindowLayer({super.key});

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    final wm = os.wm;
    final scheme = Theme.of(context).colorScheme;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        for (final w in wm.windows)
          Positioned.fromRect(
            key: ValueKey('win-${w.id}'),
            rect: w.rect,
            child: Offstage(
              offstage: w.minimized,
              child: TickerMode(
                enabled: !w.minimized,
                child: _OpenAnimation(
                  skip: w.isX11,
                  child: WindowFrame(
                    entry: w,
                    child: w.isX11
                        // A thin Flutter border keeps the frame's resize
                        // edges grabbable: X input goes to the client.
                        ? Padding(
                            padding: w.state == WinState.maximized
                                ? EdgeInsets.zero
                                : X11Bridge.kX11Pad,
                            child: X11Surface(entry: w),
                          )
                        : Material(
                            type: MaterialType.transparency,
                            child:
                                os.apps.get(w.appId)?.builder(context, w) ??
                                const SizedBox(),
                          ),
                  ),
                ),
              ),
            ),
          ),
        if (wm.preview != null)
          AnimatedPositioned(
            duration: os.anim(120),
            curve: Curves.easeOut,
            left: wm.preview!.rectIn(wm.desktop).left + 6,
            top: wm.preview!.rectIn(wm.desktop).top + 6,
            width: wm.preview!.rectIn(wm.desktop).width - 12,
            height: wm.preview!.rectIn(wm.desktop).height - 12,
            child: IgnorePointer(
              child: Container(
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.18),
                  border: Border.all(
                    color: scheme.primary.withValues(alpha: 0.7),
                    width: 2,
                  ),
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),
        if (wm.assist != null) _SnapAssistLayer(),
      ],
    );
  }
}

class _OpenAnimation extends StatelessWidget {
  const _OpenAnimation({required this.child, this.skip = false});
  final Widget child;
  final bool skip;

  @override
  Widget build(BuildContext context) {
    if (skip || NeneOS.I.prefs.reduceMotion) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.92, end: 1),
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOutCubic,
      builder: (context, v, c) => Opacity(
        opacity: ((v - 0.92) / 0.08).clamp(0.0, 1.0),
        child: Transform.scale(scale: v, child: c),
      ),
      child: child,
    );
  }
}

/// After snapping, pick which window fills the remaining zone.
class _SnapAssistLayer extends StatelessWidget {
  _SnapAssistLayer();

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    final wm = os.wm;
    final a = wm.assist!;
    final zone = a.zones.first.rectIn(wm.desktop).deflate(8);
    final candidates = wm.windows
        .where((w) => !a.exclude.contains(w.id) && !w.closing)
        .toList()
        .reversed
        .toList();
    final theme = Theme.of(context);
    return Positioned.fromRect(
      rect: zone,
      child: GlassPanel(
        radius: 16,
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.auto_awesome_mosaic_outlined,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Snap assist: choose a window',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: wm.dismissAssist,
                ),
              ],
            ),
            const SizedBox(height: 12),
            Expanded(
              child: SingleChildScrollView(
                child: Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    for (final w in candidates)
                      InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => wm.assistPick(w),
                        child: Container(
                          width: 170,
                          height: 120,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.onSurface.withValues(
                              alpha: 0.06,
                            ),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: theme.colorScheme.outlineVariant,
                            ),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              WindowIcon(w, size: 40),
                              const SizedBox(height: 10),
                              Text(
                                w.title,
                                maxLines: 2,
                                textAlign: TextAlign.center,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class ToastLayer extends StatelessWidget {
  ToastLayer({super.key});

  /// The toast column, so the X11 bridge can move live X windows out from
  /// under it (they would paint over Flutter otherwise).
  static final boxKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    return Positioned(
      right: 16,
      bottom: kTaskbarHeight + 8,
      width: 360,
      child: Column(
        key: boxKey,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final t in os.toasts)
            Padding(
              key: ValueKey(t.id),
              padding: const EdgeInsets.only(top: 8),
              child: _ToastCard(t: t),
            ),
        ],
      ),
    );
  }
}

class _ToastCard extends StatefulWidget {
  const _ToastCard({required this.t});
  final Toast t;

  @override
  State<_ToastCard> createState() => _ToastCardState();
}

class _ToastCardState extends State<_ToastCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    final t = widget.t;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final img = t.image;
    Widget leading;
    if (img != null && img.endsWith('.svg')) {
      leading = SvgPicture.file(File(img), width: 36, height: 36);
    } else if (img != null) {
      leading = ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Image.file(File(img), width: 36, height: 36, fit: BoxFit.cover,
            errorBuilder: (_, _, _) => Icon(t.icon, color: scheme.primary)),
      );
    } else {
      leading = Icon(t.icon, color: scheme.primary);
    }
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: t.onTap == null
            ? null
            : () {
                t.onTap!('default');
                os.dismissToast(t);
              },
        child: GlassPanel(
          radius: 14,
          padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: 36, child: Center(child: leading)),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (t.app != null && t.app != t.title)
                        Text(t.app!, style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
                      Text(t.title, style: theme.textTheme.titleSmall, maxLines: 2, overflow: TextOverflow.ellipsis),
                      if (t.body.isNotEmpty)
                        Text(
                          t.body,
                          style: theme.textTheme.bodySmall,
                          maxLines: 4,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                SizedBox(
                  width: 28,
                  height: 28,
                  child: (_hover || t.sticky || t.ext != null)
                      ? IconButton(
                          padding: EdgeInsets.zero,
                          iconSize: 16,
                          tooltip: 'Dismiss',
                          onPressed: () => os.dismissToast(t),
                          icon: const Icon(Icons.close),
                        )
                      : null,
                ),
              ],
            ),
            if (t.actions.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 48, top: 8, right: 6),
                child: Wrap(spacing: 8, runSpacing: 6, children: [
                  for (final (key, label) in t.actions)
                    FilledButton.tonal(
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                      ),
                      onPressed: () {
                        t.onTap?.call(key);
                        os.dismissToast(t);
                      },
                      child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                ]),
              ),
          ]),
        ),
      ),
    );
  }
}
