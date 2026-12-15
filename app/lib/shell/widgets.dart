import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../core/accounts.dart';
import '../core/apps.dart';
import '../core/os.dart';
import '../wm/wm.dart';

/// Rounded-square app icon for built-in apps.
class BuiltinIcon extends StatelessWidget {
  const BuiltinIcon(this.app, {super.key, this.size = 40});
  final AppDef app;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.28),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [app.color, Color.lerp(app.color, Colors.black, 0.35)!],
        ),
      ),
      child: Icon(app.icon, size: size * 0.58, color: Colors.white),
    );
  }
}

/// Icon of a Linux app: .desktop icon file, else a letter tile.
class LinuxIcon extends StatelessWidget {
  const LinuxIcon({super.key, this.app, this.image, this.fallbackName = '?', this.size = 40});
  final LinuxApp? app;
  final ui.Image? image;
  final String fallbackName;
  final double size;

  @override
  Widget build(BuildContext context) {
    final path = app?.iconPath;
    Widget? child;
    if (path != null && path.endsWith('.svg')) {
      child = SvgPicture.file(File(path), width: size, height: size);
    } else if (path != null) {
      child = Image.file(File(path), width: size, height: size, filterQuality: FilterQuality.medium,
          errorBuilder: (_, _, _) => _letter());
    } else if (image != null) {
      child = RawImage(image: image, width: size, height: size, filterQuality: FilterQuality.medium);
    }
    return SizedBox(width: size, height: size, child: child ?? _letter());
  }

  Widget _letter() {
    final name = app?.name ?? fallbackName;
    final hue = (name.hashCode % 360).abs().toDouble();
    final c = HSLColor.fromAHSL(1, hue, 0.55, 0.5).toColor();
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.28),
        gradient: LinearGradient(colors: [c, Color.lerp(c, Colors.black, 0.4)!]),
      ),
      alignment: Alignment.center,
      child: Text(name.isEmpty ? '?' : name.characters.first.toUpperCase(),
          style: TextStyle(color: Colors.white, fontSize: size * 0.48, fontWeight: FontWeight.bold)),
    );
  }
}

/// Icon for an open window (built-in or relayed X11 client).
class WindowIcon extends StatelessWidget {
  const WindowIcon(this.w, {super.key, this.size = 18});
  final WinEntry w;
  final double size;

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    if (w.isX11) {
      final la = w.linuxAppId == null ? null : os.apps.linuxById(w.linuxAppId!);
      final android = os.apps.get('android');
      if (la == null && w.isAndroid && android != null) return BuiltinIcon(android, size: size);
      if (la?.iconPath == null && w.xIcon != null) {
        return LinuxIcon(image: w.xIcon, size: size, fallbackName: w.title);
      }
      return LinuxIcon(app: la, image: w.xIcon, fallbackName: w.wmClass ?? w.title, size: size);
    }
    final def = os.apps.get(w.appId);
    if (def == null) return Icon(Icons.web_asset, size: size);
    return BuiltinIcon(def, size: size);
  }
}

/// Icon for an app id ('settings', or 'linux:<desktop id>').
class AppIdIcon extends StatelessWidget {
  const AppIdIcon(this.id, {super.key, this.size = 40});
  final String id;
  final double size;

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    if (id.startsWith('linux:')) {
      final a = os.apps.linuxById(id.substring(6));
      return LinuxIcon(app: a, fallbackName: id.substring(6), size: size);
    }
    final d = os.apps.get(id);
    return d == null ? Icon(Icons.apps, size: size) : BuiltinIcon(d, size: size);
  }
}

String appIdName(String id) {
  final os = NeneOS.I;
  if (id.startsWith('linux:')) return os.apps.linuxById(id.substring(6))?.name ?? id.substring(6);
  return os.apps.get(id)?.name ?? id;
}

class UserAvatar extends StatelessWidget {
  const UserAvatar(this.user, {super.key, this.size = 40});
  final UserAccount? user;
  final double size;

  @override
  Widget build(BuildContext context) {
    final u = user;
    final c = Color(u?.color ?? 0xFF94A3B8);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [c, Color.lerp(c, Colors.black, 0.35)!],
        ),
        border: Border.all(color: Colors.white.withValues(alpha: 0.25), width: size > 60 ? 3 : 1.5),
      ),
      alignment: Alignment.center,
      child: u == null
          ? Icon(Icons.person, color: Colors.white, size: size * 0.6)
          : u.isGuest
              ? Icon(Icons.person_outline, color: Colors.white, size: size * 0.6)
              : Text(u.initials,
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: size * 0.38)),
    );
  }
}

/// Translucent rounded panel used by the taskbar, launcher and flyouts.
class GlassPanel extends StatelessWidget {
  const GlassPanel({super.key, required this.child, this.radius = 18, this.padding, this.opacity});
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final double? opacity;

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final base = dark ? const Color(0xFF1A1622) : const Color(0xFFF7F3FA);
    final a = opacity ?? (os.prefs.transparency ? 0.86 : 1.0);
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: base.withValues(alpha: a),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
        boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 24, offset: Offset(0, 8))],
      ),
      child: child,
    );
  }
}

String two(int v) => v.toString().padLeft(2, '0');

String formatTime(DateTime t, {bool? h24, bool? seconds}) {
  final p = NeneOS.I.prefs;
  final use24 = h24 ?? p.use24h;
  final sec = (seconds ?? p.showSeconds) ? ':${two(t.second)}' : '';
  if (use24) return '${two(t.hour)}:${two(t.minute)}$sec';
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  return '$h:${two(t.minute)}$sec ${t.hour < 12 ? 'AM' : 'PM'}';
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const _days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

String formatDate(DateTime t) {
  switch (NeneOS.I.prefs.dateFormat) {
    case 'dd/MM/yyyy':
      return '${two(t.day)}/${two(t.month)}/${t.year}';
    case 'MM/dd/yyyy':
      return '${two(t.month)}/${two(t.day)}/${t.year}';
    case 'd MMM yyyy':
      return '${t.day} ${_months[t.month - 1]} ${t.year}';
    default:
      return '${t.year}-${two(t.month)}-${two(t.day)}';
  }
}

String formatLongDate(DateTime t) => '${_days[t.weekday - 1]}, ${t.day} ${_months[t.month - 1]}';
