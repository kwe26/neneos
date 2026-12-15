import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../core/android.dart';
import '../../core/apps.dart';
import '../../core/os.dart';
import 'common.dart';

/// Settings › Android: Waydroid container, Android apps, APK installs.
class AndroidPage extends StatefulWidget {
  AndroidPage({super.key});

  @override
  State<AndroidPage> createState() => _AndroidPageState();
}

class _AndroidPageState extends State<AndroidPage> {
  final a = AndroidService.I;
  final _apk = TextEditingController();
  late Future<String> _size = a.dataSize();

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
        if (a.state == AndroidState.unavailable) {
          return Column(children: [
            SGroup(title: 'Android', children: [
              ListTile(
                leading: Icon(Icons.android, size: 36, color: scheme.onSurfaceVariant),
                title: const Text('Android support is not included in this image'),
                subtitle: const Text('Build NeneOS with NENE_ANDROID=1 to bundle Waydroid and the Android system image.'),
              ),
            ]),
          ]);
        }
        final (label, detail) = switch (a.state) {
          AndroidState.running => ('Android is running', '${a.apps.length} apps installed'),
          AndroidState.starting => ('Starting…', a.status),
          AndroidState.stopping => ('Stopping…', a.status),
          AndroidState.error => ('Android stopped', a.error ?? ''),
          _ => ('Android is off', 'It starts by itself when you open an Android app.'),
        };
        final transitioning = a.state == AndroidState.starting || a.state == AndroidState.stopping;
        return Column(children: [
          SGroup(title: 'Android', children: [
            ListTile(
              leading: Icon(Icons.android,
                  size: 36, color: a.running ? const Color(0xFF3DDC84) : a.state == AndroidState.error ? scheme.error : null),
              title: Text(label),
              subtitle: Text(detail),
              trailing: transitioning
                  ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : a.running
                      ? OutlinedButton(onPressed: a.stop, child: const Text('Stop'))
                      : FilledButton(onPressed: a.start, child: const Text('Start')),
            ),
            SSwitch(
              icon: Icons.login,
              title: 'Start Android when I sign in',
              subtitle: 'Android apps open instantly, at the cost of about 1 GB of memory while signed in',
              value: os.sys.androidOnLogin,
              onChanged: (v) {
                os.sys.androidOnLogin = v;
                os.saveSys();
                setState(() {});
              },
            ),
            SAction(
              icon: Icons.home_outlined,
              title: 'Android home screen',
              subtitle: 'Open Android’s own launcher in a window',
              button: 'Open',
              onPressed: a.showHome,
            ),
          ]),
          SGroup(
            title: 'Get apps',
            subtitle: 'This Android has no Google Play. Install apps from F-Droid, or open any .apk file in Files.',
            children: [
              SAction(
                icon: Icons.storefront_outlined,
                title: 'F-Droid',
                subtitle: a.apps.any((x) => x.package == 'org.fdroid.fdroid')
                    ? 'Installed: a catalogue of free and open-source Android apps'
                    : 'A catalogue of free and open-source Android apps (f-droid.org)',
                button: a.apps.any((x) => x.package == 'org.fdroid.fdroid') ? 'Open' : 'Install',
                onPressed: () => a.apps.any((x) => x.package == 'org.fdroid.fdroid')
                    ? a.launch('org.fdroid.fdroid', name: 'F-Droid')
                    : a.installFdroid(),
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
                  FilledButton.tonal(onPressed: a.busy.isEmpty ? _install : null, child: const Text('Install')),
                ]),
              ),
            ],
          ),
          if (a.running)
            SGroup(title: 'Android apps', children: [
              for (final app in a.apps) _appTile(app, scheme),
            ]),
          SGroup(title: 'Storage & data', children: [
            FutureBuilder<String>(
              future: _size,
              builder: (_, s) => SInfo(icon: Icons.sd_storage_outlined, title: 'Android apps and data', value: s.data ?? '…'),
            ),
            SAction(
              icon: Icons.delete_forever_outlined,
              title: 'Remove all Android apps and data',
              subtitle: 'Stops Android and resets it to a fresh state',
              button: 'Reset',
              danger: true,
              onPressed: () => _confirmWipe(context),
            ),
          ]),
          SGroup(title: 'How it works', children: [
            const ListTile(
              leading: Icon(Icons.memory),
              title: Text('Native container, no virtual machine'),
              subtitle: Text('Android 13 (LineageOS) runs in a Waydroid container on the NeneOS kernel. It uses the '
                  'kernel’s binder driver for its IPC and the GPU through Mesa, and draws straight into its own NeneOS '
                  'window: resize it and Android adapts. There is no on-screen keyboard; type with your keyboard. '
                  'Apps built for x86-64 run directly on the processor; ARM-only apps are not supported.'),
            ),
            ListTile(
              leading: const Icon(Icons.description_outlined),
              title: const Text('Log'),
              subtitle: Text(AndroidService.logPath),
              trailing: TextButton(
                onPressed: File(AndroidService.logPath).existsSync()
                    ? () => os.openApp('editor', args: {'path': AndroidService.logPath})
                    : null,
                child: const Text('View'),
              ),
            ),
          ]),
        ]);
      },
    );
  }

  Widget _appTile(AndroidApp app, ColorScheme scheme) {
    final la = NeneOS.I.apps.linuxById('waydroid.${app.package}');
    final icon = la?.iconPath ?? AppRegistry.resolveIcon('$_dataIcons/${app.package}.png');
    final working = a.busy.contains(app.package);
    return ListTile(
      leading: icon != null
          ? Image.file(File(icon), width: 36, height: 36, errorBuilder: (_, _, _) => const Icon(Icons.android, size: 36))
          : const Icon(Icons.android, size: 36),
      title: Text(app.name),
      subtitle: Text(app.package, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
      onTap: () => a.launch(app.package, name: app.name),
      trailing: working
          ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
          : PopupMenuButton<String>(
              tooltip: 'More',
              onSelected: (v) => switch (v) {
                'open' => a.launch(app.package, name: app.name),
                'info' => a.openAppSettings(app),
                _ => a.remove(app),
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'open', child: Text('Open')),
                PopupMenuItem(value: 'info', child: Text('App info (Android)')),
                PopupMenuItem(value: 'remove', child: Text('Uninstall')),
              ],
            ),
    );
  }

  static String get _dataIcons => '${Platform.environment['HOME']}/.local/share/waydroid/data/icons';

  void _install() {
    final p = _apk.text.trim();
    if (p.isEmpty) return;
    if (!File(p).existsSync()) {
      NeneOS.I.notify('File not found', p, icon: Icons.error_outline);
      return;
    }
    a.install(p);
    _apk.clear();
  }

  Future<void> _confirmWipe(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Remove all Android apps and data?'),
        content: const Text('Every app you installed and everything they stored is deleted. This can’t be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok == true) {
      await a.wipeData();
      setState(() => _size = a.dataSize());
    }
  }
}
