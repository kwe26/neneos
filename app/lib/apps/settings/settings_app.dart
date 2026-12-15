import 'package:material_ui/material_ui.dart';

import '../../core/os.dart';
import '../../shell/widgets.dart';
import '../../wm/wm.dart';
import 'android_page.dart';
import 'atl_page.dart';
import 'network_page.dart';
import 'pages.dart';
import 'wine_page.dart';

class _Page {
  const _Page(this.id, this.title, this.icon, this.keywords, this.builder, {this.hidden = false});
  final String id;
  final String title;
  final IconData icon;
  final String keywords;
  final Widget Function() builder;

  /// Not listed (nor found by search); still reachable by id.
  final bool hidden;
}

final _pages = <_Page>[
  _Page('system', 'System', Icons.computer_outlined, 'display resolution brightness night light sound volume notifications focus power screen storage disk update upgrade recovery restore repair reinstall iso',
      () => SystemPage()),
  _Page('multitasking', 'Multitasking', Icons.grid_view_outlined, 'snap layouts assist windows shadows corners shortcuts keyboard',
      () => MultitaskingPage()),
  _Page('devices', 'Devices', Icons.keyboard_outlined, 'keyboard repeat mouse pointer speed touchpad', () => DevicesPage()),
  _Page('personalization', 'Personalization', Icons.palette_outlined, 'wallpaper background picture custom image fit theme dark light accent colour color taskbar transparency desktop icons',
      () => PersonalizationPage()),
  _Page('accounts', 'Accounts', Icons.people_alt_outlined, 'users user add account password guest administrator sign-in login avatar',
      () => AccountsPage()),
  _Page('apps', 'Apps', Icons.apps, 'installed startup pin terminal calculator linux default', () => AppsPage()),
  _Page('time', 'Time & language', Icons.translate, 'clock date time zone 24 hour format language region keyboard layout',
      () => TimePage()),
  _Page('accessibility', 'Accessibility', Icons.accessibility_new, 'text size contrast motion animation scrollbars',
      () => AccessibilityPage()),
  _Page('network', 'Network', Icons.lan_outlined, 'ethernet wifi wi-fi wireless ip address mac interface internet airplane driver broadcom realtek', () => NetworkPage()),
  _Page('android', 'Android', Icons.android, 'android apps apk translation layer atl play store f-droid mobile phone',
      () => AtlPage()),
  _Page('wine', 'Windows apps', Icons.window_outlined, 'windows wine exe msi programs games installer compatibility',
      () => WinePage()),
  // Waydroid (full Android in a container): kept, but hidden; the image no
  // longer bundles it
  _Page('waydroid', 'Android', Icons.android, 'waydroid container lineageos', () => AndroidPage(), hidden: true),
  _Page('privacy', 'Privacy & security', Icons.shield_outlined, 'sandbox security history clear lock capabilities',
      () => PrivacyPage()),
  _Page('advanced', 'Advanced', Icons.tune, 'linux desktop apps x11 compatibility nenelinuxsystem developer reset recovery environment advanced terminal root administrator backup',
      () => AdvancedPage()),
  _Page('about', 'About', Icons.info_outline, 'device name specifications version kernel processor memory', () => AboutPage()),
];

class SettingsApp extends StatefulWidget {
  const SettingsApp({super.key, required this.window});
  final WinEntry window;

  @override
  State<SettingsApp> createState() => _SettingsAppState();
}

class _SettingsAppState extends State<SettingsApp> {
  String _page = 'system';
  String _query = '';

  @override
  void initState() {
    super.initState();
    final pending = NeneOS.I.pendingSettingsPage;
    if (pending != null && _pages.any((p) => p.id == pending)) _page = pending;
    NeneOS.I.pendingSettingsPage = null;
    NeneOS.I.addListener(_deepLink);
  }

  @override
  void dispose() {
    NeneOS.I.removeListener(_deepLink);
    super.dispose();
  }

  void _deepLink() {
    final pending = NeneOS.I.pendingSettingsPage;
    if (pending != null && _pages.any((p) => p.id == pending)) {
      NeneOS.I.pendingSettingsPage = null;
      setState(() => _page = pending);
    }
  }

  void _go(String id) {
    setState(() => _page = id);
    widget.window.title = 'Settings — ${_pages.firstWhere((p) => p.id == id).title}';
    NeneOS.I.wm.touch();
  }

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    final theme = Theme.of(context);
    final q = _query.toLowerCase();
    final visible = q.isEmpty
        ? _pages.where((p) => !p.hidden).toList()
        : _pages.where((p) => !p.hidden && (p.title.toLowerCase().contains(q) || p.keywords.contains(q))).toList();
    final page = _pages.firstWhere((p) => p.id == _page);

    {
      final compact = widget.window.rect.width < 700;
      final nav = Container(
        width: compact ? 64 : 250,
        color: theme.colorScheme.onSurface.withValues(alpha: 0.03),
        child: Column(
          children: [
            if (!compact)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 16, 14, 8),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _go('accounts'),
                  child: Row(children: [
                    UserAvatar(os.user, size: 44),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(os.user?.displayName ?? '', style: theme.textTheme.titleSmall, overflow: TextOverflow.ellipsis),
                        Text(os.user?.typeLabel ?? '', style: theme.textTheme.bodySmall),
                      ]),
                    ),
                  ]),
                ),
              ),
            if (!compact)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: TextField(
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    hintText: 'Find a setting',
                    prefixIcon: const Icon(Icons.search, size: 20),
                    isDense: true,
                    filled: true,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                  ),
                ),
              ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                children: [
                  for (final p in visible)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Tooltip(
                        message: compact ? p.title : '',
                        child: ListTile(
                          dense: true,
                          selected: p.id == _page,
                          selectedTileColor: theme.colorScheme.primary.withValues(alpha: 0.12),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          leading: Icon(p.icon, size: 20),
                          title: compact ? null : Text(p.title),
                          onTap: () => _go(p.id),
                        ),
                      ),
                    ),
                  if (visible.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No matching settings')),
                ],
              ),
            ),
          ],
        ),
      );
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          nav,
          Expanded(
            child: AnimatedBuilder(
              animation: os,
              builder: (context, _) => ListView(
                key: PageStorageKey(_page),
                padding: const EdgeInsets.fromLTRB(28, 22, 28, 28),
                children: [
                  Text(page.title, style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 18),
                  page.builder(),
                ],
              ),
            ),
          ),
        ],
      );
    }
  }
}
