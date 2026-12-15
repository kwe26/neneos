import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/os.dart';
import 'taskbar.dart';
import 'widgets.dart';
import 'desktop.dart';
import '../apps/files/fs.dart';

/// The NeneOS launcher: a greeting card, search, app grids and a recent rail.
class LauncherLayer extends StatelessWidget {
  LauncherLayer({super.key});

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    final size = MediaQuery.sizeOf(context);
    final w = size.width < 820 ? size.width - 20 : 780.0;
    final h = (size.height - kTaskbarHeight - 24).clamp(300.0, 580.0);
    final left = os.prefs.taskbarAlign == 'center' ? (size.width - w) / 2 : 10.0;
    return AnimatedPositioned(
      duration: os.anim(200),
      curve: Curves.easeOutCubic,
      left: left,
      width: w,
      height: h,
      bottom: os.launcherOpen ? kTaskbarHeight + 6 : -h - 20,
      child: AnimatedOpacity(
        duration: os.anim(160),
        opacity: os.launcherOpen ? 1 : 0,
        child: os.launcherOpen ? _Launcher() : const SizedBox(),
      ),
    );
  }
}

class _Launcher extends StatefulWidget {
  _Launcher();

  @override
  State<_Launcher> createState() => _LauncherState();
}

class _LauncherState extends State<_Launcher> {
  final _search = TextEditingController();
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _search.dispose();
    _focus.dispose();
    super.dispose();
  }

  String get _greeting {
    final h = DateTime.now().hour;
    if (h < 5) return 'Good night';
    if (h < 12) return 'Good morning';
    if (h < 18) return 'Good afternoon';
    return 'Good evening';
  }

  List<String> _allIds(NeneOS os) => [
        ...os.apps.visible.map((a) => a.id),
        if (os.x11.enabled && os.sys.linuxAppsInLauncher) ...os.apps.linux.map((a) => 'linux:${a.id}'),
      ];

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    final theme = Theme.of(context);
    final q = _search.text.trim().toLowerCase();
    final results = q.isEmpty
        ? <String>[]
        : _allIds(os).where((id) {
            final name = appIdName(id).toLowerCase();
            final extra = id.startsWith('linux:') ? (os.apps.linuxById(id.substring(6))?.comment ?? '').toLowerCase() : (os.apps.get(id)?.description ?? '').toLowerCase();
            return name.contains(q) || extra.contains(q);
          }).toList();

    return Material(
      type: MaterialType.transparency,
      child: GlassPanel(
        radius: 22,
        child: Column(
          children: [
            // Header: greeting + search
            Container(
              padding: const EdgeInsets.fromLTRB(22, 20, 22, 14),
              decoration: BoxDecoration(
                borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
                gradient: LinearGradient(colors: [
                  theme.colorScheme.primary.withValues(alpha: 0.22),
                  theme.colorScheme.tertiary.withValues(alpha: 0.10),
                ]),
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      UserAvatar(os.user, size: 46),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('$_greeting, ${os.user?.displayName ?? ''}',
                                style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
                            ValueListenableBuilder<DateTime>(
                              valueListenable: os.clock,
                              builder: (_, t, _) => Text('${formatLongDate(t)} · ${formatTime(t, seconds: false)}',
                                  style: theme.textTheme.bodySmall),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _search,
                    focusNode: _focus,
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) {
                      if (results.isNotEmpty) os.openApp(results.first);
                    },
                    decoration: InputDecoration(
                      hintText: 'Search apps, settings and Linux programs',
                      prefixIcon: const Icon(Icons.search),
                      isDense: true,
                      filled: true,
                      fillColor: theme.colorScheme.surface.withValues(alpha: 0.6),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: q.isNotEmpty ? _Results(ids: results) : _Grids(),
                  ),
                  if (q.isEmpty && os.prefs.launcherShowRecent) _RecentRail(),
                ],
              ),
            ),
            const Divider(height: 1),
            _Footer(),
          ],
        ),
      ),
    );
  }
}

class _Grids extends StatelessWidget {
  _Grids();

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    final theme = Theme.of(context);
    final linux = os.x11.enabled && os.sys.linuxAppsInLauncher ? os.apps.linux : const [];
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 14, 12, 14),
      children: [
        Text('NeneOS apps', style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.primary)),
        const SizedBox(height: 8),
        Wrap(children: [for (final a in os.apps.visible) _Tile(id: a.id)]),
        const SizedBox(height: 14),
        Row(children: [
          Text('Linux apps', style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.primary)),
          const SizedBox(width: 8),
          if (os.x11.enabled)
            Text('via NeneLinuxSystem', style: theme.textTheme.bodySmall)
        ]),
        const SizedBox(height: 8),
        if (!os.x11.enabled)
          Card(
            elevation: 0,
            color: theme.colorScheme.onSurface.withValues(alpha: 0.05),
            child: ListTile(
              leading: const Icon(Icons.desktop_windows_outlined),
              title: const Text('Linux desktop apps are disabled'),
              subtitle: const Text('Turn on "Enable Linux Desktop Apps" in Settings › Advanced.'),
              trailing: FilledButton.tonal(
                onPressed: () => os.enableLinuxApps(),
                child: const Text('Enable'),
              ),
            ),
          )
        else if (linux.isEmpty)
          const Text('No Linux applications were found.')
        else
          Wrap(children: [for (final a in linux) _Tile(id: 'linux:${a.id}')]),
      ],
    );
  }
}

class _Tile extends StatefulWidget {
  const _Tile({required this.id});
  final String id;

  @override
  State<_Tile> createState() => _TileState();
}

class _TileState extends State<_Tile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    final scheme = Theme.of(context).colorScheme;
    final pinned = os.prefs.pinned.contains(widget.id);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: () => os.openApp(widget.id),
        onSecondaryTapDown: (d) async {
          final r = await showMenu<String>(
            context: context,
            position: RelativeRect.fromLTRB(d.globalPosition.dx, d.globalPosition.dy, d.globalPosition.dx, 0),
            items: [
              const PopupMenuItem(value: 'open', child: Text('Open')),
              PopupMenuItem(value: 'pin', child: Text(pinned ? 'Unpin from taskbar' : 'Pin to taskbar')),
              const PopupMenuItem(value: 'desktop', child: Text('Add to desktop')),
            ],
          );
          if (r == 'open') os.openApp(widget.id);
          if (r == 'desktop') {
            final d = '${os.userHome}/Desktop';
            Directory(d).createSync(recursive: true);
            final f = File('$d/${FsOps.uniqueName(d, '${widget.id.replaceAll(':', '-')}.desktop')}');
            f.writeAsStringSync(DesktopModel.launcherEntry(widget.id));
            os.notify('Added to the desktop', appIdName(widget.id), icon: Icons.desktop_windows_outlined);
          }
          if (r == 'pin') {
            os.updatePrefs((p) {
              if (pinned) {
                p.pinned.remove(widget.id);
              } else {
                p.pinned.add(widget.id);
              }
            });
          }
        },
        child: AnimatedContainer(
          duration: os.anim(100),
          width: 96,
          height: 100,
          margin: const EdgeInsets.all(2),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: _hover ? scheme.onSurface.withValues(alpha: 0.08) : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            children: [
              AppIdIcon(widget.id, size: 42),
              const SizedBox(height: 6),
              Text(appIdName(widget.id),
                  maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12)),
            ],
          ),
        ),
      ),
    );
  }
}

class _Results extends StatelessWidget {
  const _Results({required this.ids});
  final List<String> ids;

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    if (ids.isEmpty) {
      return const Center(child: Text('No results'));
    }
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        for (final (i, id) in ids.indexed)
          ListTile(
            selected: i == 0,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            leading: AppIdIcon(id, size: 34),
            title: Text(appIdName(id)),
            subtitle: Text(id.startsWith('linux:')
                ? 'Linux app · ${os.apps.linuxById(id.substring(6))?.comment ?? ''}'
                : 'NeneOS app · ${os.apps.get(id)?.description ?? ''}'),
            onTap: () => os.openApp(id),
          ),
      ],
    );
  }
}

class _RecentRail extends StatelessWidget {
  _RecentRail();

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    final theme = Theme.of(context);
    final recent = os.prefs.recent.where((id) => id.startsWith('linux:') ? os.x11.enabled : os.apps.get(id) != null).take(6).toList();
    void settings(String page) {
      os.pendingSettingsPage = page;
      os.openApp('settings');
    }

    return Container(
      width: 230,
      margin: const EdgeInsets.fromLTRB(0, 12, 12, 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.onSurface.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(16),
      ),
      child: ListView(
        children: [
          Text('Recent', style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.primary)),
          const SizedBox(height: 6),
          if (recent.isEmpty) Padding(padding: const EdgeInsets.all(8), child: Text('Apps you open show up here.', style: theme.textTheme.bodySmall)),
          for (final id in recent)
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 6),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              leading: AppIdIcon(id, size: 26),
              title: Text(appIdName(id), overflow: TextOverflow.ellipsis),
              onTap: () => os.openApp(id),
            ),
          const SizedBox(height: 10),
          Text('Shortcuts', style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.primary)),
          const SizedBox(height: 6),
          for (final (icon, label, page) in const [
            (Icons.palette_outlined, 'Personalize', 'personalization'),
            (Icons.people_alt_outlined, 'Accounts', 'accounts'),
            (Icons.tune, 'Advanced', 'advanced'),
            (Icons.info_outline, 'About NeneOS', 'about'),
          ])
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 6),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              leading: Icon(icon, size: 20),
              title: Text(label),
              onTap: () => settings(page),
            ),
        ],
      ),
    );
  }
}

class _Footer extends StatelessWidget {
  _Footer();

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        children: [
          PopupMenuButton<String>(
            tooltip: 'Account',
            position: PopupMenuPosition.over,
            onSelected: (v) => _userAction(os, v),
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'settings', child: ListTile(leading: Icon(Icons.manage_accounts_outlined), title: Text('Account settings'))),
              const PopupMenuItem(value: 'lock', child: ListTile(leading: Icon(Icons.lock_outline), title: Text('Lock'))),
              const PopupMenuItem(value: 'switch', child: ListTile(leading: Icon(Icons.switch_account_outlined), title: Text('Switch user'))),
              const PopupMenuItem(value: 'signout', child: ListTile(leading: Icon(Icons.logout), title: Text('Sign out'))),
            ],
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(children: [
                UserAvatar(os.user, size: 30),
                const SizedBox(width: 10),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(os.user?.displayName ?? '', style: const TextStyle(fontWeight: FontWeight.w600)),
                    Text(os.user?.typeLabel ?? '', style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ]),
            ),
          ),
          const Spacer(),
          IconButton(
            tooltip: 'Settings',
            onPressed: () => os.openApp('settings'),
            icon: const Icon(Icons.settings_outlined),
          ),
          PopupMenuButton<String>(
            tooltip: 'Power',
            position: PopupMenuPosition.over,
            icon: const Icon(Icons.power_settings_new),
            onSelected: (v) => _userAction(os, v),
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'lock', child: ListTile(leading: Icon(Icons.lock_outline), title: Text('Lock'))),
              const PopupMenuItem(value: 'restart-shell', child: ListTile(leading: Icon(Icons.refresh), title: Text('Restart shell'))),
              const PopupMenuItem(value: 'reboot', child: ListTile(leading: Icon(Icons.restart_alt), title: Text('Restart'))),
              const PopupMenuItem(value: 'poweroff', child: ListTile(leading: Icon(Icons.power_settings_new), title: Text('Shut down'))),
            ],
          ),
        ],
      ),
    );
  }
}

void _userAction(NeneOS os, String v) {
  switch (v) {
    case 'settings':
      os.pendingSettingsPage = 'accounts';
      os.openApp('settings');
    case 'lock':
      os.lock();
    case 'switch':
    case 'signout':
      os.signOut();
    case 'restart-shell':
      os.restartShell();
    case 'reboot':
    case 'poweroff':
      HapticFeedback.heavyImpact();
      os.power(v);
  }
}
