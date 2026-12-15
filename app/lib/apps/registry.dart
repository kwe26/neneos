import 'package:material_ui/material_ui.dart';

import '../core/apps.dart';
import '../core/os.dart';
import 'calculator.dart';
import 'editor.dart';
import 'files/files_app.dart';
import 'nls.dart';
import 'settings/settings_app.dart';
import 'apk_installer.dart';
import 'installer/installer_app.dart';
import '../core/installer.dart';
import 'store/store_app.dart';
import 'task_manager.dart';
import 'terminal.dart';
import 'devcon.dart';
import 'viewer.dart';

void registerBuiltinApps(AppRegistry r) {
  r.register(AppDef(
    id: 'settings',
    name: 'Settings',
    icon: Icons.settings,
    color: const Color(0xFF6C7BFF),
    description: 'Personalize NeneOS, manage users and devices',
    size: const Size(1000, 680),
    minSize: const Size(420, 320),
    single: true,
    builder: (_, w) => SettingsApp(window: w),
  ));
  r.register(AppDef(
    id: 'files',
    name: 'Files',
    icon: Icons.folder_rounded,
    color: const Color(0xFFFFA931),
    description: 'Browse and manage your files',
    size: const Size(980, 620),
    minSize: const Size(420, 300),
    builder: (_, w) => FilesApp(window: w),
  ));
  r.register(AppDef(
    id: 'editor',
    name: 'Text Editor',
    icon: Icons.edit_note_rounded,
    color: const Color(0xFF4C9AFF),
    description: 'Edit plain text files',
    size: const Size(800, 560),
    minSize: const Size(360, 240),
    builder: (_, w) => EditorApp(window: w),
  ));
  r.register(AppDef(
    id: 'viewer',
    name: 'Image Viewer',
    icon: Icons.photo_outlined,
    color: const Color(0xFFFF6FA3),
    description: 'View pictures',
    size: const Size(860, 600),
    minSize: const Size(360, 260),
    builder: (_, w) => ViewerApp(window: w),
  ));
  r.register(AppDef(
    id: 'browser',
    name: 'Web Browser',
    icon: Icons.public_rounded,
    color: const Color(0xFFFF7139),
    description: 'Browse the web with Firefox',
    builder: (_, _) => const SizedBox(),
    launch: (args) {
      final os = NeneOS.I;
      final b = os.browser;
      if (b == null) {
        os.notify('No web browser', 'Install one from the Store.', icon: Icons.public_off);
        return;
      }
      os.launchLinux(b, files: [if (args?['url'] is String) args!['url'] as String]);
    },
  ));
  r.register(AppDef(
    id: 'store',
    name: 'Store',
    icon: Icons.storefront_rounded,
    color: const Color(0xFF7C5CFF),
    description: 'Get apps from Flathub',
    size: const Size(1040, 680),
    minSize: const Size(640, 420),
    single: true,
    builder: (_, w) => StoreAppView(window: w),
  ));
  r.register(AppDef(
    id: 'android',
    name: 'Android',
    icon: Icons.android,
    color: const Color(0xFF3DDC84),
    description: 'Android apps and APK installs',
    builder: (_, _) => const SizedBox(),
    launch: (_) {
      final os = NeneOS.I;
      os.pendingSettingsPage = 'android';
      os.openApp('settings');
    },
  ));
  final boot = InstallerService.bootMode;
  r.register(AppDef(
    id: 'installer',
    name: switch (boot) {
      BootMode.recovery => 'NeneOS Recovery',
      BootMode.installed => 'Updates & recovery',
      _ => 'Install NeneOS',
    },
    icon: boot == BootMode.recovery ? Icons.healing : Icons.download_for_offline_rounded,
    color: const Color(0xFFFF8FB1),
    description: 'Install NeneOS on this PC, update it, or restore it',
    size: const Size(900, 620),
    minSize: const Size(640, 480),
    single: true,
    // on the desktop in live / recovery sessions; installed: Settings › System
    hidden: boot == BootMode.installed || !InstallerService.available,
    builder: (_, w) => InstallerApp(window: w),
  ));
  r.register(AppDef(
    id: 'android-install',
    name: 'Install Android app',
    icon: Icons.android,
    color: const Color(0xFF3DDC84),
    hidden: true,
    size: const Size(560, 500),
    minSize: const Size(420, 360),
    builder: (_, w) => ApkInstaller(window: w),
  ));
  r.register(AppDef(
    id: 'terminal',
    name: 'Terminal',
    icon: Icons.terminal,
    color: const Color(0xFF2B2735),
    description: 'Command line with tabs',
    size: const Size(820, 520),
    minSize: const Size(360, 220),
    builder: (_, w) => TerminalApp(window: w),
  ));
  r.register(AppDef(
    id: 'taskmgr',
    name: 'Task Manager',
    icon: Icons.monitor_heart_outlined,
    color: const Color(0xFF4C9AFF),
    description: 'Open apps, processes, CPU and memory (Ctrl+Shift+Esc)',
    size: const Size(880, 600),
    minSize: const Size(620, 420),
    single: true,
    builder: (_, w) => TaskManagerApp(window: w),
  ));
  r.register(AppDef(
    id: 'devcon',
    name: 'Dev Containers',
    icon: Icons.inventory_2_outlined,
    color: const Color(0xFFE95420),
    description: 'Ubuntu containers with their own apt and disk',
    size: const Size(900, 600),
    minSize: const Size(520, 360),
    single: true,
    builder: (_, w) => DevconApp(window: w),
  ));
  r.register(AppDef(
    id: 'calculator',
    name: 'Calculator',
    icon: Icons.calculate_outlined,
    color: const Color(0xFFFF8F5A),
    description: 'Standard and scientific calculator',
    size: const Size(380, 600),
    minSize: const Size(300, 420),
    builder: (_, w) => CalculatorApp(window: w),
  ));
  r.register(AppDef(
    id: 'nls',
    name: 'NeneLinuxSystem',
    icon: Icons.device_hub,
    color: const Color(0xFF12B886),
    description: 'Linux desktop app compatibility (X11)',
    size: const Size(760, 620),
    minSize: const Size(420, 360),
    single: true,
    builder: (_, w) => NlsApp(window: w),
  ));
}
