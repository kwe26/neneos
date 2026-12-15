import 'package:material_ui/material_ui.dart';

import '../../core/os.dart';
import '../../core/wine.dart';
import 'common.dart';

/// Settings › Windows apps: Windows programs through Wine. Needs Linux apps
/// (Wine's windows are X11 windows), so the switch stays off and greyed out
/// until those are turned on.
class WinePage extends StatefulWidget {
  WinePage({super.key});

  @override
  State<WinePage> createState() => _WinePageState();
}

class _WinePageState extends State<WinePage> {
  NeneOS get os => NeneOS.I;
  final wine = WineService.I;

  @override
  void initState() {
    super.initState();
    wine.refreshVersion();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([os, wine, os.x11]),
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        if (!WineService.available) {
          return const Column(children: [
            SGroup(title: 'Windows apps', children: [
              ListTile(
                leading: Icon(Icons.window_outlined),
                title: Text('Wine isn’t part of this NeneOS build'),
                subtitle: Text('Windows programs can’t be run.'),
              ),
            ]),
          ]);
        }
        final linux = os.sys.linuxApps;
        final on = wine.enabled;
        return Column(children: [
          SGroup(
            title: 'Windows apps',
            subtitle: 'Run Windows programs (.exe, .msi) with Wine. ${wine.version.isEmpty ? '' : wine.version}',
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.window_outlined),
                title: const Text('Run Windows apps', style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(!linux
                    ? 'Needs Linux desktop apps: turn them on first.'
                    : on
                        ? 'Open .exe and .msi files from Files; installed programs appear in the launcher.'
                        : 'Off'),
                value: on,
                onChanged: !linux || wine.busy
                    ? null
                    : (v) async {
                        os.updateSys((s) => s.wine = v);
                        if (v && !wine.ready) await wine.setup();
                        os.apps.scanLinux();
                      },
              ),
              if (!linux)
                SAction(
                  icon: Icons.desktop_windows_outlined,
                  title: 'Linux desktop apps are off',
                  subtitle: 'Windows apps run on NeneLinuxSystem’s X11 pathway.',
                  button: 'Turn on',
                  onPressed: () => os.enableLinuxApps(),
                ),
              if (wine.busy)
                ListTile(
                  leading: const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5)),
                  title: Text(wine.status ?? 'Working…'),
                ),
              if (wine.error != null)
                ListTile(
                  leading: Icon(Icons.error_outline, color: scheme.error),
                  title: Text(wine.error!, style: TextStyle(color: scheme.error)),
                ),
            ],
          ),
          if (on && wine.ready && !wine.busy) ...[
            SGroup(title: 'Programs', children: [
              SAction(
                icon: Icons.folder_open_outlined,
                title: 'C: drive',
                subtitle: wine.cDrive.replaceFirst(os.userHome, '~'),
                button: 'Open',
                onPressed: () => os.openApp('files', args: {'path': wine.cDrive}),
              ),
              SAction(
                icon: Icons.delete_sweep_outlined,
                title: 'Uninstall a program',
                button: 'Open',
                onPressed: () => wine.tool('uninstaller', 'Uninstall programs'),
              ),
              SAction(
                icon: Icons.monitor_heart_outlined,
                title: 'Task manager',
                subtitle: 'See and end running Windows programs',
                button: 'Open',
                onPressed: () => wine.tool('taskmgr', 'Task manager'),
              ),
            ]),
            SGroup(title: 'Compatibility', children: [
              SChoice<String>(
                icon: Icons.history_toggle_off,
                title: 'Report Windows version',
                subtitle: 'Some older programs only start on an older Windows',
                value: os.sys.wineVersion,
                options: WineService.versions,
                onChanged: (v) {
                  os.updateSys((s) => s.wineVersion = v);
                  wine.setWindowsVersion(v);
                },
              ),
              SSwitch(
                icon: Icons.palette_outlined,
                title: 'Match the NeneOS look',
                subtitle: 'Windows programs use NeneOS’s mode, accent colour and display scale',
                value: os.sys.wineTheme,
                onChanged: (v) {
                  os.updateSys((s) => s.wineTheme = v);
                  if (v) wine.applyTheme(force: true);
                },
              ),
              SAction(
                icon: Icons.settings_outlined,
                title: 'Wine settings',
                subtitle: 'Drives, audio, graphics and per-program options (winecfg)',
                button: 'Open',
                onPressed: () => wine.tool('winecfg', 'Wine settings'),
              ),
            ]),
            SGroup(title: 'Reset', children: [
              SAction(
                icon: Icons.restart_alt,
                title: 'Remove all Windows programs',
                subtitle: 'Deletes this account’s C: drive, with every program and its settings',
                button: 'Remove',
                danger: true,
                onPressed: () async {
                  if (await confirm(context, 'Remove all Windows programs?',
                      'This account’s C: drive is deleted: every installed Windows program and its files and settings.',
                      ok: 'Remove', danger: true)) {
                    await wine.reset();
                  }
                },
              ),
            ]),
          ],
        ]);
      },
    );
  }
}
