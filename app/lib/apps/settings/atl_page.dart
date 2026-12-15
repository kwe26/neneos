import 'dart:io';

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/atl.dart';
import '../../core/os.dart';
import 'common.dart';

/// Settings › Android: Android apps through Android Translation Layer.
class AtlPage extends StatefulWidget {
  AtlPage({super.key});

  @override
  State<AtlPage> createState() => _AtlPageState();
}

class _AtlPageState extends State<AtlPage> {
  final a = AtlService.I;
  final _apk = TextEditingController();
  late Future<String> _size = a.dataSize();

  @override
  void initState() {
    super.initState();
    a.scan();
  }

  @override
  void dispose() {
    _apk.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    return ListenableBuilder(
      listenable: a,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        if (!a.available) {
          return Column(children: [
            SGroup(title: 'Android', children: [
              ListTile(
                leading: Icon(Icons.android, size: 36, color: scheme.onSurfaceVariant),
                title: const Text('Android support is not included in this image'),
                subtitle: const Text('Build NeneOS with NENE_ATL=1 to include Android Translation Layer.'),
              ),
            ]),
          ]);
        }
        return Column(children: [
          SGroup(title: 'Android', children: [
            ListTile(
              leading: const Icon(Icons.android, size: 36, color: Color(0xFF3DDC84)),
              title: const Text('Android apps run like any other app'),
              subtitle: Text(_userApps.isEmpty
                  ? 'No Android apps installed yet. Install one from an .apk file below.'
                  : '${_userApps.length} Android app${_userApps.length == 1 ? '' : 's'} installed'),
            ),
          ]),
          SGroup(
            title: 'Get apps',
            subtitle: 'There’s no Play Store app. Download an .apk (F-Droid has many free apps) and open it in Files, '
                'or install it here.',
            children: [
              SAction(
                icon: Icons.storefront_outlined,
                title: 'F-Droid',
                subtitle: 'Browse free and open-source Android apps (f-droid.org) and download their .apk',
                button: 'Browse',
                onPressed: () => os.openUrl('https://f-droid.org/packages/'),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
                child: Row(children: [
                  Expanded(
                    child: TextField(
                      controller: _apk,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'Install an APK file',
                        hintText: '/home/…/Downloads/app.apk',
                        prefixIcon: Icon(Icons.android, size: 20),
                      ),
                      onSubmitted: (_) => _install(),
                    ),
                  ),
                  const SizedBox(width: 10),
                  a.busy.any((b) => b.endsWith('.apk'))
                      ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                      : FilledButton.tonal(onPressed: _install, child: const Text('Install')),
                ]),
              ),
            ],
          ),
          _playServices(scheme),
          if (_userApps.isNotEmpty)
            SGroup(title: 'Android apps', children: [
              for (final app in _userApps) _appTile(app, scheme),
            ]),
          SGroup(title: 'Storage & data', children: [
            FutureBuilder<String>(
              future: _size,
              builder: (_, s) => SInfo(icon: Icons.sd_storage_outlined, title: 'Android apps and data', value: s.data ?? '…'),
            ),
          ]),
          SGroup(title: 'How it works', children: const [
            ListTile(
              leading: Icon(Icons.memory),
              title: Text('No emulator, no container'),
              subtitle: Text('Android Translation Layer runs each app as an ordinary NeneOS program: its code runs on '
                  'ART (Android’s runtime), and the Android features it uses are provided by NeneOS directly, drawn '
                  'with GTK into a normal window. Apps start in seconds and use only their own memory. Not every app '
                  'works yet, since only part of Android is implemented. Apps that need Google Play services use microG '
                  'when it is installed (see above). '
                  'Use the ← button in the window’s title bar (or Alt+Left) for Android’s Back.'),
            ),
          ]),
        ]);
      },
    );
  }

  List<AtlApp> get _userApps => a.apps.where((x) => !AtlService.playPackages.contains(x.package)).toList();

  Widget _playServices(ColorScheme scheme) {
    final on = a.microg;
    return SGroup(
      title: 'Google Play services',
      subtitle: 'Many apps ask for Google Play services: for sign-in with Google, push notifications, maps or '
          'location. NeneOS can provide them with microG, a free reimplementation. It is downloaded from '
          'microG’s own releases (about 110 MB) and checked against microG’s signing key before it is installed.',
      children: [
        ListTile(
          leading: Icon(on ? Icons.verified_outlined : Icons.extension_outlined, size: 32,
              color: on ? const Color(0xFF3DDC84) : scheme.onSurfaceVariant),
          title: Text(on ? 'microG ${a.microgVersion}'.trim() : 'Basic stand-in'),
          subtitle: Text(on
              ? 'Apps find Google Play services and the Play Store’s licensing. Open microG Settings to sign in '
                  'with a Google account or run its self-check.'
              : 'Apps that only check that Play services exist can start, but Google sign-in, push notifications '
                  'and maps don’t work.'),
          trailing: a.microgBusy
              ? null
              : on
                  ? PopupMenuButton<String>(
                      tooltip: 'More',
                      onSelected: (v) async {
                        switch (v) {
                          case 'settings':
                            final app = a.byPackage('com.google.android.gms');
                            if (app != null) await a.launch(app);
                          case 'update':
                            await a.installMicrog();
                            if (mounted) setState(() => _size = a.dataSize());
                          case 'remove':
                            if (await confirm(context, 'Remove microG?',
                                'Android apps get the basic stand-in again. Google accounts signed in through microG are forgotten.',
                                ok: 'Remove', danger: true)) {
                              await a.removeMicrog();
                              if (mounted) setState(() => _size = a.dataSize());
                            }
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'settings', child: Text('microG Settings')),
                        PopupMenuItem(value: 'update', child: Text('Check for an update')),
                        PopupMenuItem(value: 'remove', child: Text('Remove')),
                      ],
                    )
                  : FilledButton.tonal(
                      onPressed: () => a.installMicrog().then((_) {
                        if (mounted) setState(() => _size = a.dataSize());
                      }),
                      child: const Text('Install microG')),
        ),
        if (a.microgBusy)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(a.microgStatus, style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
              const SizedBox(height: 6),
              LinearProgressIndicator(value: a.microgProgress > 0 ? a.microgProgress : null),
            ]),
          ),
      ],
    );
  }

  Widget _icon(AtlApp app) {
    final p = app.icon;
    const fallback = Icon(Icons.android, size: 36);
    if (p == null) return fallback;
    if (p.endsWith('.svg')) return SvgPicture.file(File(p), width: 36, height: 36);
    return Image.file(File(p), width: 36, height: 36, errorBuilder: (_, _, _) => fallback);
  }

  Widget _appTile(AtlApp app, ColorScheme scheme) {
    final working = a.busy.contains(app.package);
    return ListTile(
      leading: _icon(app),
      title: Text(app.name),
      subtitle: Text(app.package, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
      onTap: () => a.launch(app),
      trailing: working
          ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
          : PopupMenuButton<String>(
              tooltip: 'More',
              onSelected: (v) async {
                switch (v) {
                  case 'open':
                    a.launch(app);
                  case 'log':
                    NeneOS.I.openApp('editor', args: {'path': a.logPath(app.package)});
                  case 'clear':
                    if (await confirm(context, 'Clear ${app.name}’s data?',
                        'Its settings and files are deleted; the app stays installed.', ok: 'Clear', danger: true)) {
                      await a.clearData(app);
                      setState(() => _size = a.dataSize());
                    }
                  case 'remove':
                    if (!mounted) return;
                    if (await confirm(context, 'Uninstall ${app.name}?', 'The app and its data are removed.',
                        ok: 'Uninstall', danger: true)) {
                      await a.uninstall(app);
                      setState(() => _size = a.dataSize());
                    }
                }
              },
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'open', child: Text('Open')),
                if (File(a.logPath(app.package)).existsSync())
                  const PopupMenuItem(value: 'log', child: Text('View log')),
                const PopupMenuItem(value: 'clear', child: Text('Clear data')),
                const PopupMenuItem(value: 'remove', child: Text('Uninstall')),
              ],
            ),
    );
  }

  void _install() {
    final p = _apk.text.trim();
    if (p.isEmpty) return;
    if (!File(p).existsSync()) {
      NeneOS.I.notify('File not found', p, icon: Icons.error_outline);
      return;
    }
    a.install(p).then((_) {
      if (mounted) setState(() => _size = a.dataSize());
    });
    _apk.clear();
  }
}
