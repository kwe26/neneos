import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/backlight.dart';
import '../../core/audio.dart';
import '../../core/input.dart';
import '../../core/installer.dart';
import '../../core/locale.dart';
import '../../core/accounts.dart';
import '../../core/os.dart';
import '../../core/prefs.dart';
import '../../core/storage.dart';
import '../../core/system_info.dart';
import '../../core/wallpaper.dart';
import '../../shell/shell.dart';
import '../../shell/widgets.dart';
import '../terminal.dart';
import 'common.dart';
import 'advanced_terminal.dart';

NeneOS get _os => NeneOS.I;
void _p(void Function(UserPrefs p) f) => _os.updatePrefs(f);

const accentColors = <int>[
  0xFFFF8FB1, 0xFFE64980, 0xFFBE4BDB, 0xFF7950F2, 0xFF4C6EF5, 0xFF228BE6,
  0xFF15AABF, 0xFF12B886, 0xFF40C057, 0xFF82C91E, 0xFFFAB005, 0xFFFD7E14, 0xFFFA5252, 0xFF868E96,
];

// ====================================================================== System

class SystemPage extends StatelessWidget {
  SystemPage({super.key});

  @override
  Widget build(BuildContext context) {
    final p = _os.prefs;
    return Column(children: [
      _DisplayGroup(),
      _SoundGroup(),
      SGroup(title: 'Notifications', children: [
        SSwitch(
          icon: Icons.notifications_none,
          title: 'Notifications',
          subtitle: 'Show alerts from apps and NeneOS',
          value: p.notifications,
          onChanged: (v) => _p((p) => p.notifications = v),
        ),
        SSwitch(
          icon: Icons.do_not_disturb_on_outlined,
          title: 'Focus (do not disturb)',
          subtitle: 'Notifications go straight to the notification list',
          value: p.dnd,
          onChanged: (v) => _p((p) => p.dnd = v),
        ),
        SSwitch(icon: Icons.lock_outline, title: 'Show notifications on the lock screen', value: p.notificationsOnLock, onChanged: (v) => _p((p) => p.notificationsOnLock = v)),
        SAction(
          icon: Icons.clear_all,
          title: 'Notification history',
          subtitle: '${_os.notificationLog.length} notifications',
          button: 'Clear',
          onPressed: () {
            _os.notificationLog.clear();
            _os.updatePrefs((_) {});
          },
        ),
      ]),
      if (InstallerService.available)
        SGroup(title: 'Updates & recovery', children: [
          SAction(
            icon: InstallerService.bootMode == BootMode.installed ? Icons.system_update_alt : Icons.download_for_offline_outlined,
            title: InstallerService.bootMode == BootMode.installed ? 'Update NeneOS or restart into recovery' : 'Install NeneOS on this PC',
            subtitle: InstallerService.bootMode == BootMode.installed
                ? 'Update from a NeneOS .iso file; repair or restore from the recovery image'
                : 'You’re running NeneOS from a USB stick or DVD',
            button: 'Open',
            onPressed: () => _os.openApp('installer'),
          ),
        ]),
      SGroup(title: 'Power', children: [
        SChoice<int>(
          icon: Icons.monitor_outlined,
          title: 'Turn off the screen after',
          value: p.screenBlankMinutes,
          options: const {0: 'Never', 1: '1 minute', 5: '5 minutes', 10: '10 minutes', 15: '15 minutes', 30: '30 minutes'},
          onChanged: (v) => _p((p) => p.screenBlankMinutes = v),
        ),
        SAction(icon: Icons.restart_alt, title: 'Restart', subtitle: 'Restart the computer', button: 'Restart', onPressed: () => _os.power('reboot')),
        SAction(icon: Icons.power_settings_new, title: 'Shut down', subtitle: 'Turn the computer off', button: 'Shut down', onPressed: () => _os.power('poweroff')),
      ]),
      _StorageGroup(),
    ]);
  }
}

class _DisplayGroup extends StatefulWidget {
  _DisplayGroup();

  @override
  State<_DisplayGroup> createState() => _DisplayGroupState();
}

class _DisplayGroupState extends State<_DisplayGroup> {
  late Future<List<DisplayOutput>> _outs = SystemInfo.displays();

  @override
  Widget build(BuildContext context) {
    final p = _os.prefs;
    return FutureBuilder<List<DisplayOutput>>(
      future: _outs,
      builder: (context, snap) {
        final outs = snap.data ?? const <DisplayOutput>[];
        return SGroup(title: 'Display', children: [
          if (snap.connectionState != ConnectionState.done)
            const ListTile(title: Text('Detecting displays…'), trailing: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)))
          else if (outs.isEmpty)
            const SInfo(icon: Icons.monitor, title: 'Displays', value: 'Not available (xrandr missing or not on X11)')
          else
            for (final o in outs) ...[
              SChoice<String>(
                icon: Icons.aspect_ratio,
                title: 'Resolution — ${o.name}${o.primary ? ' (primary)' : ''}',
                subtitle: o.rate.isEmpty ? null : 'Refresh rate ${o.rate} Hz',
                value: o.current,
                options: {for (final m in o.modes) m: m.replaceAll('x', ' × ')},
                onChanged: (m) async {
                  final ok = await SystemInfo.setMode(o.name, m);
                  if (!ok && context.mounted) snack(context, 'Could not change the resolution.');
                  setState(() => _outs = SystemInfo.displays());
                },
              ),
              SChoice<String>(
                icon: Icons.screen_rotation_outlined,
                title: 'Orientation — ${o.name}',
                value: 'normal',
                options: const {'normal': 'Landscape', 'left': 'Portrait', 'inverted': 'Landscape (flipped)', 'right': 'Portrait (flipped)'},
                onChanged: (r) => SystemInfo.setRotation(o.name, r),
              ),
            ],
          SChoice<double>(
            icon: Icons.zoom_in_map_outlined,
            title: 'Scale',
            subtitle: 'Size of text, apps and other items',
            value: p.uiScale,
            options: {
              0.0: 'Automatic (${(effectiveUiScale(0, View.of(context).physicalSize / View.of(context).devicePixelRatio) * 100).round()}%)',
              1.0: '100%',
              1.25: '125%',
              1.5: '150%',
              1.75: '175%',
              2.0: '200%',
            },
            onChanged: (v) => _os.updatePrefs((p) => p.uiScale = v),
          ),
          ListenableBuilder(
            listenable: Backlight.I,
            builder: (_, _) => Backlight.I.available
                ? SSlider(
                    icon: Icons.brightness_6_outlined,
                    title: 'Brightness',
                    subtitle: 'Screen backlight',
                    value: Backlight.I.level,
                    min: 0.01,
                    max: 1,
                    label: (v) => '${(v * 100).round()}%',
                    onChanged: Backlight.I.set,
                  )
                : SSlider(
                    icon: Icons.brightness_6_outlined,
                    title: 'Brightness',
                    subtitle: 'This screen has no adjustable backlight: NeneOS dims the picture instead',
                    value: p.brightness,
                    min: 0.3,
                    max: 1,
                    label: (v) => '${(v * 100).round()}%',
                    onChanged: (v) => _p((p) => p.brightness = v),
                  ),
          ),
          SSwitch(
            icon: Icons.nightlight_outlined,
            title: 'Night light',
            subtitle: 'Warmer colours to help you sleep',
            value: p.nightLight,
            onChanged: (v) => _p((p) => p.nightLight = v),
          ),
          if (p.nightLight)
            SSlider(
              title: 'Night light strength',
              value: p.nightLightStrength,
              min: 0,
              max: 1,
              label: (v) => '${(v * 100).round()}%',
              onChanged: (v) => _p((p) => p.nightLightStrength = v),
            ),
        ]);
      },
    );
  }
}

class _StorageGroup extends StatefulWidget {
  _StorageGroup();

  @override
  State<_StorageGroup> createState() => _StorageGroupState();
}

class _StorageGroupState extends State<_StorageGroup> {
  final _disks = SystemInfo.disks();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Map<String, String>>>(
      future: _disks,
      builder: (context, snap) => SGroup(title: 'Storage', children: [
        for (final d in snap.data ?? const <Map<String, String>>[])
          ListTile(
            leading: const Icon(Icons.storage_outlined),
            title: Text(d['mount'] == '/' ? 'System (${d['fs']})' : d['mount']!),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 6),
                LinearProgressIndicator(
                  value: (int.tryParse(d['pct']!.replaceAll('%', '')) ?? 0) / 100,
                  borderRadius: BorderRadius.circular(4),
                  minHeight: 6,
                ),
                const SizedBox(height: 4),
                Text('${d['used']} used of ${d['size']} · ${d['avail']} free'),
              ],
            ),
          ),
        SAction(
          icon: Icons.cleaning_services_outlined,
          title: 'Clean up',
          subtitle: 'Remove recent-app history and cached window snapshots',
          button: 'Clean',
          onPressed: () {
            _p((p) => p.recent = <String>[]);
            for (final w in _os.wm.windows) {
              w.snapshot = null;
            }
            snack(context, 'Cleaned up.');
          },
        ),
      ]),
    );
  }
}

// ====================================================================== Multitasking

class MultitaskingPage extends StatelessWidget {
  MultitaskingPage({super.key});

  @override
  Widget build(BuildContext context) {
    final p = _os.prefs;
    return Column(children: [
      SGroup(title: 'Snap windows', subtitle: 'Arrange windows side by side, like a pro.', children: [
        SSwitch(icon: Icons.grid_view, title: 'Snap windows', value: p.snapEnabled, onChanged: (v) => _p((p) => p.snapEnabled = v)),
        SSwitch(
          icon: Icons.open_with,
          title: 'Snap when dragging a window to the screen edges',
          value: p.snapEdgeDrag,
          onChanged: p.snapEnabled ? (v) => _p((p) => p.snapEdgeDrag = v) : null,
        ),
        SSwitch(
          icon: Icons.dashboard_customize_outlined,
          title: 'Show snap layouts when hovering the maximize button',
          value: p.snapLayoutsOnHover,
          onChanged: p.snapEnabled ? (v) => _p((p) => p.snapLayoutsOnHover = v) : null,
        ),
        SSwitch(
          icon: Icons.auto_awesome_mosaic_outlined,
          title: 'Snap assist',
          subtitle: 'After snapping a window, suggest what to put next to it',
          value: p.snapAssist,
          onChanged: p.snapEnabled ? (v) => _p((p) => p.snapAssist = v) : null,
        ),
      ]),
      SGroup(title: 'Windows', children: [
        SSwitch(icon: Icons.blur_linear, title: 'Window shadows', value: p.windowShadows, onChanged: (v) => _p((p) => p.windowShadows = v)),
        SSwitch(icon: Icons.rounded_corner, title: 'Rounded window corners', value: p.roundedCorners, onChanged: (v) => _p((p) => p.roundedCorners = v)),
      ]),
      const SGroup(title: 'Keyboard shortcuts', children: [
        SInfo(title: 'Open the launcher', value: 'Super  or  Ctrl+Alt+Space'),
        SInfo(title: 'Snap left / right / maximize', value: 'Super + ← / → / ↑'),
        SInfo(title: 'Minimize or restore', value: 'Super + ↓'),
        SInfo(title: 'Show desktop', value: 'Super + D'),
        SInfo(title: 'Lock', value: 'Super + L'),
        SInfo(title: 'Close window', value: 'Alt + F4'),
      ]),
    ]);
  }
}

// ====================================================================== Devices

class DevicesPage extends StatelessWidget {
  DevicesPage({super.key});

  @override
  Widget build(BuildContext context) {
    final p = _os.prefs;
    return Column(children: [
      SGroup(title: 'Keyboard', children: [
        SSlider(
          icon: Icons.keyboard_outlined,
          title: 'Repeat delay',
          value: p.keyRepeatDelay.toDouble(),
          min: 150,
          max: 1000,
          divisions: 17,
          label: (v) => '${v.round()} ms',
          onChanged: (v) => _p((p) => p.keyRepeatDelay = v.round()),
        ),
        SSlider(
          icon: Icons.speed,
          title: 'Repeat rate',
          value: p.keyRepeatRate.toDouble(),
          min: 5,
          max: 60,
          divisions: 11,
          label: (v) => '${v.round()} / s',
          onChanged: (v) => _p((p) => p.keyRepeatRate = v.round()),
        ),
        const _KeyTest(),
      ]),
      _PointerGroups(),
    ]);
  }
}

class _KeyTest extends StatelessWidget {
  const _KeyTest();

  @override
  Widget build(BuildContext context) => const Padding(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 12),
        child: TextField(decoration: InputDecoration(labelText: 'Type here to test your keyboard settings')),
      );
}

// ====================================================================== Personalization

Future<void> _browseWallpaper(BuildContext context) async {
  final path = await pickImage(context, title: 'Choose a wallpaper');
  if (path == null) return;
  final err = await Wallpapers.setFromFile(path);
  if (err != null && context.mounted) {
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Couldn’t use that picture'),
        content: Text(err),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
      ),
    );
  }
}

class _WallpaperTile extends StatelessWidget {
  const _WallpaperTile({required this.label, required this.selected, required this.onTap, this.image, this.child});

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final ImageProvider? image;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Column(children: [
        Container(
          width: 160,
          height: 90,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: image == null ? theme.colorScheme.surfaceContainerHighest : null,
            border: Border.all(
                color: selected ? theme.colorScheme.primary : image == null ? theme.colorScheme.outlineVariant : Colors.transparent,
                width: selected ? 3 : 1.5),
            image: image == null ? null : DecorationImage(image: image!, fit: BoxFit.cover),
          ),
          child: child,
        ),
        const SizedBox(height: 4),
        Text(label, style: theme.textTheme.bodySmall),
      ]),
    );
  }
}

class PersonalizationPage extends StatelessWidget {
  PersonalizationPage({super.key});

  @override
  Widget build(BuildContext context) {
    final p = _os.prefs;
    final theme = Theme.of(context);
    return Column(children: [
      SGroup(title: 'Background', children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final e in wallpapers.entries)
                _WallpaperTile(
                  label: e.value,
                  selected: p.wallpaper == e.key,
                  onTap: () => Wallpapers.choose(e.key),
                  image: Wallpapers.image(e.key, thumb: true),
                ),
              if (Wallpapers.isCustom(p.wallpaper))
                _WallpaperTile(
                  label: 'Your picture',
                  selected: true,
                  onTap: () {},
                  image: Wallpapers.image(p.wallpaper, thumb: true),
                ),
              _WallpaperTile(
                label: 'Browse…',
                selected: false,
                onTap: () => _browseWallpaper(context),
                child: Icon(Icons.add_photo_alternate_outlined, size: 34, color: theme.colorScheme.primary),
              ),
            ],
          ),
        ),
        if (Wallpapers.isCustom(p.wallpaper))
          ListTile(
            leading: const Icon(Icons.aspect_ratio),
            title: const Text('Fit'),
            subtitle: const Text('How your picture fills the screen'),
            trailing: DropdownButton<String>(
              value: Wallpapers.fits.containsKey(p.wallpaperFit) ? p.wallpaperFit : 'fill',
              onChanged: (v) => _p((p) => p.wallpaperFit = v ?? 'fill'),
              items: [
                for (final f in Wallpapers.fits.entries) DropdownMenuItem(value: f.key, child: Text(f.value)),
              ],
            ),
          ),
      ]),
      SGroup(title: 'Colours', children: [
        ListTile(
          leading: const Icon(Icons.contrast),
          title: const Text('Mode'),
          trailing: SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: false, icon: Icon(Icons.light_mode_outlined), label: Text('Light')),
              ButtonSegment(value: true, icon: Icon(Icons.dark_mode_outlined), label: Text('Dark')),
            ],
            selected: {p.darkMode},
            onSelectionChanged: (s) => _p((p) => p.darkMode = s.first),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.palette_outlined),
          title: const Text('Accent colour'),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 6),
            child: ColorSwatchPicker(colors: accentColors, value: p.accent, onChanged: (c) => _p((p) => p.accent = c)),
          ),
        ),
        SSwitch(
          icon: Icons.blur_on,
          title: 'Transparency effects',
          subtitle: 'Translucent taskbar, launcher and panels',
          value: p.transparency,
          onChanged: (v) => _p((p) => p.transparency = v),
        ),
      ]),
      SGroup(title: 'Taskbar', children: [
        SChoice<String>(
          icon: Icons.align_horizontal_center,
          title: 'Alignment',
          value: p.taskbarAlign,
          options: const {'center': 'Centre', 'left': 'Left'},
          onChanged: (v) => _p((p) => p.taskbarAlign = v),
        ),
        SSwitch(icon: Icons.label_outline, title: 'Show labels next to icons', value: p.taskbarLabels, onChanged: (v) => _p((p) => p.taskbarLabels = v)),
        SSwitch(icon: Icons.event_outlined, title: 'Show the date in the system tray', value: p.showDate, onChanged: (v) => _p((p) => p.showDate = v)),
      ]),
      SGroup(title: 'Desktop & launcher', children: [
        SSwitch(icon: Icons.apps, title: 'Show desktop icons', value: p.desktopIcons, onChanged: (v) => _p((p) => p.desktopIcons = v)),
        SSwitch(icon: Icons.history, title: 'Show recent apps in the launcher', value: p.launcherShowRecent, onChanged: (v) => _p((p) => p.launcherShowRecent = v)),
      ]),
    ]);
  }
}

// ====================================================================== Accounts

class AccountsPage extends StatelessWidget {
  AccountsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final os = _os;
    final me = os.user!;
    final theme = Theme.of(context);
    return AnimatedBuilder(
      animation: os.accounts,
      builder: (context, _) => Column(children: [
        SGroup(title: 'Your info', children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              UserAvatar(me, size: 84),
              const SizedBox(width: 18),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(me.displayName, style: theme.textTheme.headlineSmall),
                    Text('${me.typeLabel} · @${me.username}', style: theme.textTheme.bodyMedium),
                    if (me.lastLogin != null) Text('Signed in ${formatDate(me.lastLogin!)} ${formatTime(me.lastLogin!, seconds: false)}', style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
            ]),
          ),
          if (!me.isGuest) ...[
            SAction(
              icon: Icons.badge_outlined,
              title: 'Display name',
              subtitle: me.displayName,
              button: 'Rename',
              onPressed: () async {
                final v = await promptText(context, 'Change display name', label: 'Display name', initial: me.displayName);
                if (v != null && v.trim().isNotEmpty) {
                  me.displayName = v.trim();
                  os.accounts.save();
                  os.updatePrefs((_) {});
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.face_outlined),
              title: const Text('Avatar colour'),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 6),
                child: ColorSwatchPicker(
                  colors: avatarColors,
                  value: me.color,
                  onChanged: (c) {
                    me.color = c;
                    os.accounts.save();
                    os.updatePrefs((_) {});
                  },
                ),
              ),
            ),
            SAction(
              icon: Icons.password,
              title: 'Password',
              subtitle: me.hasPassword ? 'Your account is protected by a password' : 'No password set — anyone can sign in',
              button: me.hasPassword ? 'Change' : 'Add',
              onPressed: () => _changePassword(context, me),
            ),
            if (me.hasPassword)
              SAction(
                icon: Icons.no_encryption_gmailerrorred_outlined,
                title: 'Remove password',
                button: 'Remove',
                onPressed: () async {
                  if (await _verifyMe(context, me)) {
                    os.accounts.setPassword(me, null);
                    if (context.mounted) snack(context, 'Password removed.');
                  }
                },
              ),
          ] else
            const ListTile(
              leading: Icon(Icons.info_outline),
              title: Text('You are using the Guest account'),
              subtitle: Text('Guest settings and files are erased when you sign out. Create your own account below.'),
            ),
        ]),
        SGroup(title: 'Other users', children: [
          for (final u in os.accounts.users.where((u) => u.id != me.id))
            ListTile(
              leading: UserAvatar(u, size: 38),
              title: Text(u.displayName),
              subtitle: Text('${u.typeLabel} · @${u.username}${u.hasPassword ? '' : ' · no password'}'),
              trailing: u.isGuest
                  ? null
                  : PopupMenuButton<String>(
                      onSelected: (v) => _userAction(context, u, v),
                      itemBuilder: (_) => [
                        PopupMenuItem(value: 'admin', child: Text(u.isAdmin ? 'Change to standard user' : 'Make administrator')),
                        const PopupMenuItem(value: 'reset', child: Text('Reset password')),
                        const PopupMenuItem(value: 'remove', child: Text('Remove account')),
                      ],
                    ),
            ),
          SAction(
            icon: Icons.person_add_alt,
            title: 'Add someone',
            subtitle: os.accounts.hasAdmin ? 'Requires administrator approval' : 'The first account you create becomes the administrator',
            button: 'Add account',
            onPressed: () => _addUser(context),
          ),
        ]),
        SGroup(title: 'Sign-in options', subtitle: 'Changes here apply to everyone and need administrator approval.', children: [
          SSwitch(
            icon: Icons.login,
            title: 'Sign in to Guest automatically at startup',
            value: os.sys.autoLoginGuest,
            onChanged: (v) => _sys(context, (s) => s.autoLoginGuest = v),
          ),
          SSwitch(
            icon: Icons.person_outline,
            title: 'Guest account',
            subtitle: 'Let people use this device without an account',
            value: os.sys.guestEnabled,
            onChanged: (v) => _sys(context, (s) => s.guestEnabled = v),
          ),
          SSwitch(
            icon: Icons.delete_sweep_outlined,
            title: 'Erase Guest data when signing out',
            value: os.sys.wipeGuestOnSignOut,
            onChanged: (v) => _sys(context, (s) => s.wipeGuestOnSignOut = v),
          ),
          SSwitch(
            icon: Icons.lock_outline,
            title: 'Require a password to unlock',
            value: os.sys.lockRequiresPassword,
            onChanged: (v) => _sys(context, (s) => s.lockRequiresPassword = v),
          ),
          SSwitch(
            icon: Icons.people_outline,
            title: 'Show the list of users on the sign-in screen',
            value: os.sys.showUserList,
            onChanged: (v) => _sys(context, (s) => s.showUserList = v),
          ),
        ]),
      ]),
    );
  }
}

Future<void> _sys(BuildContext context, void Function(SystemPrefs s) f) async {
  if (!await requireAdmin(context, 'Allow changes to sign-in options for all users?')) return;
  _os.updateSys(f);
}

Future<bool> _verifyMe(BuildContext context, UserAccount me) async {
  if (!me.hasPassword) return true;
  final pw = await promptText(context, 'Confirm it\'s you', label: 'Current password', obscure: true, ok: 'Continue');
  if (pw == null) return false;
  if (_os.accounts.verify(me, pw)) return true;
  if (context.mounted) snack(context, 'Incorrect password.');
  return false;
}

Future<void> _changePassword(BuildContext context, UserAccount me) async {
  if (!await _verifyMe(context, me)) return;
  if (!context.mounted) return;
  final a = TextEditingController(), b = TextEditingController();
  String? error;
  await showDialog<void>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, setState) => AlertDialog(
        title: Text(me.hasPassword ? 'Change password' : 'Create a password'),
        content: SizedBox(
          width: 340,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: a, obscureText: true, autofocus: true, decoration: const InputDecoration(labelText: 'New password')),
            TextField(controller: b, obscureText: true, decoration: InputDecoration(labelText: 'Confirm password', errorText: error)),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              if (a.text != b.text) return setState(() => error = 'Passwords don\'t match');
              try {
                _os.accounts.setPassword(me, a.text);
                Navigator.pop(c);
                snack(context, 'Password updated.');
              } on AccountError catch (e) {
                setState(() => error = e.message);
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
}

Future<void> _addUser(BuildContext context) async {
  if (!await requireAdmin(context, 'Allow adding a new account to this device?')) return;
  if (!context.mounted) return;
  final name = TextEditingController(), user = TextEditingController(), pw = TextEditingController(), pw2 = TextEditingController();
  var admin = !_os.accounts.hasAdmin;
  String? error;
  await showDialog<void>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, setState) => AlertDialog(
        icon: const Icon(Icons.person_add_alt, size: 34),
        title: const Text('Create an account'),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: name,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Full name'),
              onChanged: (v) {
                if (user.text.isEmpty || user.text == _slug(v.substring(0, v.isEmpty ? 0 : v.length - 1))) {
                  user.text = _slug(v);
                }
              },
            ),
            TextField(controller: user, decoration: const InputDecoration(labelText: 'User name', helperText: 'lowercase letters, digits, - and _')),
            TextField(controller: pw, obscureText: true, decoration: const InputDecoration(labelText: 'Password (optional)')),
            TextField(controller: pw2, obscureText: true, decoration: const InputDecoration(labelText: 'Confirm password')),
            const SizedBox(height: 8),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: admin,
              onChanged: _os.accounts.hasAdmin ? (v) => setState(() => admin = v ?? false) : null,
              title: const Text('Administrator'),
              subtitle: const Text('Can add users and change device-wide settings'),
            ),
            if (error != null) Text(error!, style: TextStyle(color: Theme.of(c).colorScheme.error)),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              if (pw.text != pw2.text) return setState(() => error = 'Passwords don\'t match');
              try {
                final u = _os.accounts.create(username: user.text, displayName: name.text, password: pw.text, isAdmin: admin);
                Navigator.pop(c);
                _os.notify('Account created', '${u.displayName} can now sign in to NeneOS.', icon: Icons.person_add_alt);
              } on AccountError catch (e) {
                setState(() => error = e.message);
              }
            },
            child: const Text('Create'),
          ),
        ],
      ),
    ),
  );
}

String _slug(String v) => v.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_-]+'), '').replaceFirst(RegExp(r'^[^a-z_]+'), '');

Future<void> _userAction(BuildContext context, UserAccount u, String action) async {
  final acc = _os.accounts;
  try {
    switch (action) {
      case 'admin':
        if (await requireAdmin(context, 'Change the account type of ${u.displayName}?')) acc.setAdmin(u, !u.isAdmin);
      case 'reset':
        if (!await requireAdmin(context, 'Reset the password of ${u.displayName}?') || !context.mounted) return;
        final pw = await promptText(context, 'New password for ${u.displayName}', label: 'Leave empty to remove', obscure: true);
        if (pw != null) acc.setPassword(u, pw);
      case 'remove':
        if (!await requireAdmin(context, 'Remove the account ${u.displayName}?') || !context.mounted) return;
        if (await confirm(context, 'Remove ${u.displayName}?', 'Their settings and files in ~/users/${u.username} will be deleted.', ok: 'Remove', danger: true)) {
          acc.remove(u);
        }
    }
  } on AccountError catch (e) {
    if (context.mounted) snack(context, e.message);
  }
}

// ====================================================================== Apps

class AppsPage extends StatelessWidget {
  AppsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final p = _os.prefs;
    return Column(children: [
      SGroup(title: 'NeneOS apps', children: [
        for (final a in _os.apps.visible)
          ListTile(
            leading: BuiltinIcon(a, size: 34),
            title: Text(a.name),
            subtitle: Text(a.description),
            trailing: Wrap(spacing: 4, children: [
              IconButton(
                tooltip: p.pinned.contains(a.id) ? 'Unpin from taskbar' : 'Pin to taskbar',
                isSelected: p.pinned.contains(a.id),
                selectedIcon: const Icon(Icons.push_pin),
                icon: const Icon(Icons.push_pin_outlined),
                onPressed: () => _p((p) {
                  if (!p.pinned.remove(a.id)) p.pinned.add(a.id);
                }),
              ),
              FilledButton.tonal(onPressed: () => _os.openApp(a.id), child: const Text('Open')),
            ]),
          ),
      ]),
      SGroup(title: 'Startup', subtitle: 'Apps that open when you sign in.', children: [
        for (final a in _os.apps.visible)
          SSwitch(
            title: a.name,
            value: p.startupApps.contains(a.id),
            onChanged: (v) => _p((p) {
              p.startupApps.remove(a.id);
              if (v) p.startupApps.add(a.id);
            }),
          ),
      ]),
      SGroup(title: 'Terminal', children: [
        SSlider(
          icon: Icons.format_size,
          title: 'Font size',
          value: p.terminalFontSize,
          min: 9,
          max: 24,
          divisions: 15,
          label: (v) => '${v.round()} pt',
          onChanged: (v) => _p((p) => p.terminalFontSize = v.roundToDouble()),
        ),
        SChoice<String>(
          icon: Icons.color_lens_outlined,
          title: 'Colour scheme',
          value: p.terminalTheme,
          options: {for (final k in terminalThemes.keys) k: k[0].toUpperCase() + k.substring(1)},
          onChanged: (v) => _p((p) => p.terminalTheme = v),
        ),
        SSwitch(icon: Icons.text_fields, title: 'Blinking cursor', value: p.terminalCursorBlink, onChanged: (v) => _p((p) => p.terminalCursorBlink = v)),
      ]),
      SGroup(title: 'Calculator', children: [
        SSwitch(icon: Icons.functions, title: 'Open in scientific mode', value: p.calcScientific, onChanged: (v) => _p((p) => p.calcScientific = v)),
      ]),
      SGroup(
        title: 'Linux apps',
        subtitle: _os.x11.enabled ? '${_os.apps.linux.length} apps available through NeneLinuxSystem.' : 'Turn on "Enable Linux Desktop Apps" in Advanced to use them.',
        children: [
          if (_os.x11.enabled)
            for (final a in _os.apps.linux)
              ListTile(
                leading: LinuxIcon(app: a, size: 32),
                title: Text(a.name),
                subtitle: Text(a.comment.isEmpty ? a.command : a.comment, maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: FilledButton.tonal(onPressed: () => _os.launchLinux(a), child: const Text('Open')),
              )
          else
            const ListTile(leading: Icon(Icons.desktop_access_disabled_outlined), title: Text('Linux desktop apps are disabled')),
        ],
      ),
    ]);
  }
}

// ====================================================================== Time & language

class TimePage extends StatelessWidget {
  TimePage({super.key});

  @override
  Widget build(BuildContext context) {
    final p = _os.prefs;
    final tz = DateTime.now().timeZoneName;
    final off = DateTime.now().timeZoneOffset;
    return Column(children: [
      SGroup(title: 'Date & time', children: [
        ValueListenableBuilder<DateTime>(
          valueListenable: _os.clock,
          builder: (_, t, _) => ListTile(
            leading: const Icon(Icons.schedule),
            title: Text(formatTime(t, seconds: true), style: Theme.of(context).textTheme.headlineSmall),
            subtitle: Text(formatLongDate(t)),
          ),
        ),
        SSwitch(icon: Icons.access_time, title: '24-hour clock', value: p.use24h, onChanged: (v) => _p((p) => p.use24h = v)),
        SSwitch(icon: Icons.timer_outlined, title: 'Show seconds in the system tray', value: p.showSeconds, onChanged: (v) => _p((p) => p.showSeconds = v)),
        SChoice<String>(
          icon: Icons.calendar_month_outlined,
          title: 'Date format',
          value: p.dateFormat,
          options: const {'yyyy-MM-dd': '2026-12-31', 'dd/MM/yyyy': '31/12/2026', 'MM/dd/yyyy': '12/31/2026', 'd MMM yyyy': '31 Dec 2026'},
          onChanged: (v) => _p((p) => p.dateFormat = v),
        ),
        _TimeZoneTile(),
        SChoice<String>(
          icon: Icons.keyboard_outlined,
          title: 'Keyboard layout',
          value: LocaleService.layouts.containsKey(_os.sys.keyboardLayout) ? _os.sys.keyboardLayout : 'us',
          options: LocaleService.layouts,
          onChanged: (v) {
            _os.updateSys((s) => s.keyboardLayout = v);
            LocaleService.applyKeyboard(v);
          },
        ),
        SChoice<String>(
          icon: Icons.view_week_outlined,
          title: 'First day of week',
          value: p.firstDayOfWeek,
          options: const {'Monday': 'Monday', 'Sunday': 'Sunday', 'Saturday': 'Saturday'},
          onChanged: (v) => _p((p) => p.firstDayOfWeek = v),
        ),
        SInfo(icon: Icons.public, title: 'Time zone', value: '$tz (UTC${off.isNegative ? '-' : '+'}${two(off.inHours.abs())}:${two(off.inMinutes.abs() % 60)})'),
        const SInfo(icon: Icons.sync, title: 'Time source', value: 'Hardware clock (set by the system)'),
      ]),
      SGroup(title: 'Language & region', children: [
        SChoice<String>(
          icon: Icons.translate,
          title: 'Display language',
          value: p.language,
          options: const {'English (United States)': 'English (United States)', 'English (United Kingdom)': 'English (United Kingdom)', 'English (India)': 'English (India)'},
          onChanged: (v) => _p((p) => p.language = v),
        ),
        SChoice<String>(
          icon: Icons.flag_outlined,
          title: 'Region',
          value: p.region,
          options: const {'Worldwide': 'Worldwide', 'United States': 'United States', 'United Kingdom': 'United Kingdom', 'Japan': 'Japan', 'Germany': 'Germany', 'India': 'India'},
          onChanged: (v) => _p((p) => p.region = v),
        ),
        const SInfo(icon: Icons.keyboard_alt_outlined, title: 'Keyboard layout', value: 'Set by X11 (default: us)'),
      ]),
    ]);
  }
}

// ====================================================================== Accessibility

class AccessibilityPage extends StatelessWidget {
  AccessibilityPage({super.key});

  @override
  Widget build(BuildContext context) {
    final p = _os.prefs;
    return Column(children: [
      SGroup(title: 'Vision', children: [
        SSlider(
          icon: Icons.format_size,
          title: 'Text size',
          value: p.textScale,
          min: 0.8,
          max: 1.6,
          divisions: 8,
          label: (v) => '${(v * 100).round()}%',
          onChanged: (v) => _p((p) => p.textScale = double.parse(v.toStringAsFixed(1))),
        ),
        const Padding(padding: EdgeInsets.fromLTRB(72, 0, 16, 12), child: Text('The quick brown fox jumps over the lazy dog.')),
        SSwitch(icon: Icons.contrast, title: 'High contrast', value: p.highContrast, onChanged: (v) => _p((p) => p.highContrast = v)),
        SSwitch(icon: Icons.unfold_more, title: 'Always show scrollbars', value: p.alwaysShowScrollbars, onChanged: (v) => _p((p) => p.alwaysShowScrollbars = v)),
      ]),
      SGroup(title: 'Motion', children: [
        SSwitch(
          icon: Icons.animation,
          title: 'Reduce motion',
          subtitle: 'Turn off window and panel animations',
          value: p.reduceMotion,
          onChanged: (v) => _p((p) => p.reduceMotion = v),
        ),
        SSlider(
          icon: Icons.slow_motion_video,
          title: 'Animation speed',
          value: p.animationSpeed,
          min: 0.5,
          max: 2,
          divisions: 6,
          label: (v) => '${v.toStringAsFixed(2)}×',
          onChanged: p.reduceMotion ? (_) {} : (v) => _p((p) => p.animationSpeed = v),
        ),
      ]),
    ]);
  }
}

// ====================================================================== Privacy & security

class PrivacyPage extends StatelessWidget {
  PrivacyPage({super.key});

  @override
  Widget build(BuildContext context) {
    final sb = SystemInfo.sandbox();
    final noNew = sb['NoNewPrivs'] == '1';
    final caps = int.tryParse(sb['CapEff'] ?? '', radix: 16) ?? -1;
    return Column(children: [
      SGroup(title: 'Device security', subtitle: 'NeneOS runs its whole desktop inside a locked-down, unprivileged session.', children: [
        ListTile(
          leading: Icon(noNew && caps == 0 ? Icons.verified_user : Icons.gpp_maybe_outlined,
              color: noNew && caps == 0 ? Colors.green : Colors.orange, size: 34),
          title: Text(noNew && caps == 0 ? 'Your device is protected' : 'Running outside the NeneOS sandbox'),
          subtitle: const Text('Read-only system, no administrator rights for the desktop session.'),
        ),
        SInfo(icon: Icons.person_outline, title: 'Session user', value: '${sb['User']} (uid ${sb['Uid'] ?? '?'})'),
        SInfo(icon: Icons.block, title: 'Privilege escalation (no_new_privs)', value: noNew ? 'Blocked' : 'Allowed'),
        SInfo(icon: Icons.key_off_outlined, title: 'Effective capabilities', value: caps == 0 ? 'None' : (sb['CapEff'] ?? '?')),
        SInfo(icon: Icons.filter_alt_outlined, title: 'Seccomp', value: switch (sb['Seccomp']) { '2' => 'Filtering', '1' => 'Strict', _ => 'Off' }),
        SInfo(icon: Icons.album_outlined, title: 'System files', value: SystemInfo.isLiveSession ? 'Live image (read-only, reset at boot)' : 'Read-only for the session'),
      ]),
      SGroup(title: 'Activity history', children: [
        SAction(
          icon: Icons.history,
          title: 'Recent apps',
          subtitle: '${_os.prefs.recent.length} entries',
          button: 'Clear',
          onPressed: () => _p((p) => p.recent = <String>[]),
        ),
        SAction(
          icon: Icons.terminal,
          title: 'Terminal history',
          subtitle: 'Commands you typed in the Terminal',
          button: 'Clear',
          onPressed: () {
            try {
              final f = File('${Storage.userHome(_os.user!.username).path}/.bash_history');
              if (f.existsSync()) f.deleteSync();
              snack(context, 'Terminal history cleared.');
            } catch (_) {}
          },
        ),
      ]),
      SGroup(title: 'Lock', children: [
        SAction(icon: Icons.lock_outline, title: 'Lock this device now', button: 'Lock', onPressed: _os.lock),
      ]),
    ]);
  }
}

// ====================================================================== Advanced

class AdvancedPage extends StatelessWidget {
  AdvancedPage({super.key});

  @override
  Widget build(BuildContext context) {
    final os = _os;
    final x = os.x11;
    final theme = Theme.of(context);
    return AnimatedBuilder(
      animation: x,
      builder: (context, _) => Column(children: [
        const AdvancedTerminalGroup(),
        SGroup(title: 'Linux compatibility', subtitle: 'Run regular Linux (X11) desktop programs inside NeneOS.', children: [
          CheckboxListTile(
            secondary: const Icon(Icons.desktop_windows_outlined),
            title: const Text('Enable Linux Desktop Apps', style: TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(x.busy
                ? 'Setting up NeneLinuxSystem…'
                : x.enabled
                    ? 'NeneLinuxSystem is relaying X11 windows on ${x.display}'
                    : (x.error != null ? 'Last attempt failed: ${x.error}' : 'Opens NeneLinuxSystem and sets up the X11 pathway')),
            value: x.enabled || x.busy,
            onChanged: x.busy
                ? null
                : (v) async {
                    if (v == true) {
                      await os.enableLinuxApps();
                    } else {
                      await os.disableLinuxApps();
                    }
                  },
          ),
          if (x.enabled) ...[
            _X11Info(),
            SAction(icon: Icons.open_in_new, title: 'NeneLinuxSystem', subtitle: 'Status, Linux apps and windows', button: 'Open', onPressed: () => os.openApp('nls')),
            SAction(
              icon: Icons.refresh,
              title: 'Rescan applications',
              subtitle: '${os.apps.linux.length} found in /usr/share/applications',
              button: 'Rescan',
              onPressed: () => os.apps.scanLinux(),
            ),
          ],
          SSwitch(
            icon: Icons.photo_camera_outlined,
            title: 'Show live snapshots of covered Linux windows',
            subtitle: 'When NeneOS UI is drawn above a Linux window, keep showing its last frame',
            value: os.sys.x11Snapshots,
            onChanged: (v) => os.updateSys((s) => s.x11Snapshots = v),
          ),
          SSwitch(
            icon: Icons.apps_outage_outlined,
            title: 'Show Linux apps in the launcher',
            value: os.sys.linuxAppsInLauncher,
            onChanged: (v) => os.updateSys((s) => s.linuxAppsInLauncher = v),
          ),
          SSwitch(
            icon: Icons.stop_circle_outlined,
            title: 'Close Linux apps when turning compatibility off',
            value: os.sys.killLinuxAppsOnDisable,
            onChanged: (v) => os.updateSys((s) => s.killLinuxAppsOnDisable = v),
          ),
        ]),
        SGroup(title: 'Developer options', children: [
          SSwitch(icon: Icons.speed, title: 'Performance overlay', subtitle: 'Frame timing graphs for the shell', value: os.prefs.performanceOverlay, onChanged: (v) => _p((p) => p.performanceOverlay = v)),
          SSwitch(icon: Icons.tag, title: 'Show window and X11 ids in title bars', value: os.prefs.showWindowIds, onChanged: (v) => _p((p) => p.showWindowIds = v)),
          ExpansionTile(
            leading: const Icon(Icons.data_object),
            title: const Text('Environment variables'),
            children: [
              for (final e in (Platform.environment.entries.toList()..sort((a, b) => a.key.compareTo(b.key))))
                ListTile(dense: true, title: Text(e.key, style: theme.textTheme.labelMedium), subtitle: SelectableText(e.value)),
            ],
          ),
          SInfo(icon: Icons.memory, title: 'Kernel command line', value: SystemInfo.cmdline),
        ]),
        SGroup(title: 'Reset & recovery', children: [
          SAction(icon: Icons.refresh, title: 'Restart the shell', subtitle: 'Reloads NeneOS without rebooting', button: 'Restart', onPressed: os.restartShell),
          SAction(
            icon: Icons.settings_backup_restore,
            title: 'Reset my settings',
            subtitle: 'Restore defaults for ${os.user?.displayName}',
            button: 'Reset',
            onPressed: () async {
              if (await confirm(context, 'Reset your settings?', 'Theme, taskbar, apps and other preferences return to their defaults.', ok: 'Reset')) {
                Storage.delete('prefs/${os.user!.id}.json');
                os.login(os.user!);
              }
            },
          ),
          SAction(
            icon: Icons.delete_forever_outlined,
            title: 'Reset NeneOS',
            subtitle: 'Remove all accounts, files and settings',
            button: 'Reset',
            danger: true,
            onPressed: () async {
              if (!await requireAdmin(context, 'Erase all NeneOS accounts and data?') || !context.mounted) return;
              if (!await confirm(context, 'Erase everything?', 'All accounts, their files and settings will be deleted. The shell restarts afterwards.', ok: 'Erase', danger: true)) return;
              try {
                Storage.root.deleteSync(recursive: true);
                final users = Directory('${Storage.home}/users');
                if (users.existsSync()) users.deleteSync(recursive: true);
              } catch (_) {}
              os.restartShell();
            },
          ),
        ]),
      ]),
    );
  }
}

class _X11Info extends StatelessWidget {
  _X11Info();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Map<String, dynamic>?>(
      future: _os.x11.info(),
      builder: (context, snap) {
        final i = snap.data;
        if (i == null) return const SizedBox();
        return Column(children: [
          SInfo(icon: Icons.desktop_windows_outlined, title: 'Window manager', value: '${i['wm']} · ${i['clients']} client(s)'),
          SInfo(icon: Icons.tv, title: 'X server', value: '${i['vendor'] ?? '?'} ${i['release'] ?? ''} on ${i['display'] ?? '?'}'),
          SInfo(icon: Icons.aspect_ratio, title: 'Screen', value: '${i['width']}×${i['height']}, ${i['depth']}-bit'),
        ]);
      },
    );
  }
}

// ====================================================================== About

class AboutPage extends StatelessWidget {
  AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    final os = _os;
    final theme = Theme.of(context);
    final info = <String, String>{
      'Device name': os.sys.deviceName,
      'Operating system': SystemInfo.osName,
      'Shell': 'NeneOS Shell 2.0 (Flutter)',
      'Kernel': SystemInfo.kernel,
      'Processor': '${SystemInfo.cpuModel} (${Platform.numberOfProcessors} threads)',
      'Memory': '${SystemInfo.memTotalMb} MiB (${SystemInfo.memAvailableMb} MiB available)',
      'Display server': 'X11 ${Platform.environment['DISPLAY'] ?? ''}',
      'Session': SystemInfo.isLiveSession ? 'Live (changes reset at reboot)' : 'Installed',
      'Uptime': SystemInfo.formatDuration(SystemInfo.uptime),
      'Signed in as': '${os.user?.displayName} (${os.user?.typeLabel})',
    };
    return Column(children: [
      Padding(
        padding: const EdgeInsets.only(bottom: 20),
        child: Row(children: [
          ClipRRect(borderRadius: BorderRadius.circular(22), child: Image.asset('assets/nene.png', width: 96, height: 96, fit: BoxFit.cover)),
          const SizedBox(width: 20),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('NeneOS', style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700)),
              Text(SystemInfo.osName, style: theme.textTheme.titleMedium),
              Text('A tiny, friendly OS built on Ubuntu and Flutter.', style: theme.textTheme.bodySmall),
            ]),
          ),
        ]),
      ),
      SGroup(title: 'Device specifications', children: [
        for (final e in info.entries) SInfo(title: e.key, value: e.value),
        SAction(
          icon: Icons.copy,
          title: 'Copy specifications',
          button: 'Copy',
          onPressed: () {
            Clipboard.setData(ClipboardData(text: info.entries.map((e) => '${e.key}: ${e.value}').join('\n')));
            snack(context, 'Copied to the clipboard.');
          },
        ),
        SAction(
          icon: Icons.drive_file_rename_outline,
          title: 'Rename this device',
          button: 'Rename',
          onPressed: () async {
            if (!await requireAdmin(context, 'Rename this device?') || !context.mounted) return;
            final v = await promptText(context, 'Rename this device', label: 'Device name', initial: os.sys.deviceName);
            if (v != null && v.trim().isNotEmpty) os.updateSys((s) => s.deviceName = v.trim());
          },
        ),
      ]),
    ]);
  }
}


/// Time zone: the current one, and a searchable list to change it.
class _TimeZoneTile extends StatefulWidget {
  @override
  State<_TimeZoneTile> createState() => _TimeZoneTileState();
}

class _TimeZoneTileState extends State<_TimeZoneTile> {
  String zone = LocaleService.current();

  Future<void> _pick() async {
    final zones = await LocaleService.zones();
    if (!mounted) return;
    final search = TextEditingController();
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
        final q = search.text.trim().toLowerCase().replaceAll(' ', '_');
        final list = q.isEmpty ? zones : zones.where((z) => z.toLowerCase().contains(q)).toList();
        return AlertDialog(
          title: const Text('Time zone'),
          content: SizedBox(
            width: 420,
            height: 420,
            child: Column(children: [
              TextField(
                controller: search,
                autofocus: true,
                onChanged: (_) => set(() {}),
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search for a city or region'),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: ListView.builder(
                  itemCount: list.length,
                  itemExtent: 40,
                  itemBuilder: (_, i) => ListTile(
                    dense: true,
                    selected: list[i] == zone,
                    title: Text(list[i].replaceAll('_', ' ')),
                    onTap: () => Navigator.pop(ctx, list[i]),
                  ),
                ),
              ),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
        );
      }),
    );
    search.dispose();
    if (picked == null || picked == zone) return;
    final err = await LocaleService.setZone(picked);
    if (!mounted) return;
    if (err != null) {
      _os.notify('Time zone', err, icon: Icons.error_outline);
    } else {
      setState(() => zone = picked);
      _os.clock.value = DateTime.now();
    }
  }

  @override
  Widget build(BuildContext context) => ListTile(
        leading: const Icon(Icons.public),
        title: const Text('Time zone'),
        subtitle: Text(zone.replaceAll('_', ' ')),
        trailing: const Icon(Icons.chevron_right),
        onTap: _pick,
      );
}


// ---------------------------------------------------------------- sound

class _SoundGroup extends StatefulWidget {
  @override
  State<_SoundGroup> createState() => _SoundGroupState();
}

class _SoundGroupState extends State<_SoundGroup> {
  final audio = AudioService.I;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    audio.refresh();
    _poll = Timer.periodic(const Duration(seconds: 4), (_) => audio.refresh()); // headphones, USB/Bluetooth audio
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: audio,
      builder: (context, _) {
        final p = _os.prefs;
        String pick(List<AudioDevice> l) => (l.where((d) => d.isDefault).firstOrNull ?? l.firstOrNull)?.name ?? '';
        return Column(children: [
          SGroup(title: 'Sound', children: [
            if (!audio.available)
              const ListTile(
                leading: Icon(Icons.speaker_outlined),
                title: Text('Sound server is starting…'),
                subtitle: Text('If this stays, no sound card was found.'),
              ),
            if (audio.outputs.isNotEmpty)
              SChoice<String>(
                icon: Icons.speaker_outlined,
                title: 'Output device',
                value: pick(audio.outputs),
                options: {for (final d in audio.outputs) d.name: d.description},
                onChanged: audio.setOutput,
              ),
            SSlider(
              icon: p.muted || p.volume == 0 ? Icons.volume_off_outlined : (p.volume < 0.5 ? Icons.volume_down_outlined : Icons.volume_up_outlined),
              title: 'Volume',
              value: p.volume,
              min: 0,
              max: 1,
              label: (v) => '${(v * 100).round()}%',
              onChanged: (v) {
                _p((p) => p.volume = v);
                _os.volumeFeedback();
              },
            ),
            SSwitch(icon: Icons.volume_off_outlined, title: 'Mute', value: p.muted, onChanged: (v) => _p((p) => p.muted = v)),
            SSwitch(
              icon: Icons.graphic_eq,
              title: 'Play a sound when changing the volume',
              value: p.volumeFeedback,
              onChanged: (v) => _p((p) => p.volumeFeedback = v),
            ),
            SSwitch(
              icon: Icons.music_note_outlined,
              title: 'System sounds',
              subtitle: 'Sign-in, notifications, errors, USB drives',
              value: p.systemSounds,
              onChanged: (v) {
                _p((p) => p.systemSounds = v);
                if (v) _os.sound('notify');
              },
            ),
            SAction(
              icon: Icons.play_circle_outline,
              title: 'Test the speakers',
              button: 'Play',
              onPressed: () => audio.play('login'),
            ),
          ]),
          if (audio.inputs.isNotEmpty)
            SGroup(title: 'Microphone', children: [
              SChoice<String>(
                icon: Icons.mic_none,
                title: 'Input device',
                value: pick(audio.inputs),
                options: {for (final d in audio.inputs) d.name: d.description},
                onChanged: audio.setInput,
              ),
              SSlider(
                icon: audio.micMuted ? Icons.mic_off_outlined : Icons.mic_none,
                title: 'Input volume',
                value: audio.micVolume.clamp(0, 1),
                min: 0,
                max: 1,
                label: (v) => '${(v * 100).round()}%',
                onChanged: audio.setMicVolume,
              ),
              SSwitch(icon: Icons.mic_off_outlined, title: 'Mute microphone', value: audio.micMuted, onChanged: audio.setMicMuted),
            ]),
        ]);
      },
    );
  }
}

// ---------------------------------------------------------------- mouse & touchpad

class _PointerGroups extends StatefulWidget {
  @override
  State<_PointerGroups> createState() => _PointerGroupsState();
}

class _PointerGroupsState extends State<_PointerGroups> {
  final input = InputService.I;

  @override
  void initState() {
    super.initState();
    input.scan();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: input,
      builder: (context, _) {
        final p = _os.prefs;
        String speed(double v) => v == 0 ? 'Default' : (v < 0 ? 'Slower' : 'Faster');
        final mice = input.devices.where((d) => !d.touchpad).map((d) => d.name).toSet().join(', ');
        final pads = input.devices.where((d) => d.touchpad).map((d) => d.name).toSet().join(', ');
        return Column(children: [
          SGroup(title: 'Mouse', subtitle: mice.isEmpty ? 'No mouse connected: settings apply when one is.' : mice, children: [
            SSlider(
              icon: Icons.mouse_outlined,
              title: 'Pointer speed',
              value: p.mouseSpeed,
              min: -1,
              max: 1,
              divisions: 20,
              label: speed,
              onChanged: (v) => _p((p) => p.mouseSpeed = v),
            ),
            SSwitch(
              icon: Icons.speed,
              title: 'Mouse acceleration',
              subtitle: 'Fast movements go further. Turn off for precise aiming (games, drawing).',
              value: p.mouseAccel,
              onChanged: (v) => _p((p) => p.mouseAccel = v),
            ),
            SSwitch(
              icon: Icons.swap_vert,
              title: 'Reverse scrolling direction',
              subtitle: 'Content moves the way the wheel turns ("natural" scrolling)',
              value: p.mouseNatural,
              onChanged: (v) => _p((p) => p.mouseNatural = v),
            ),
            SChoice<bool>(
              icon: Icons.ads_click,
              title: 'Primary button',
              value: p.leftHanded,
              options: const {false: 'Left', true: 'Right (left-handed)'},
              onChanged: (v) => _p((p) => p.leftHanded = v),
            ),
            SSwitch(
              icon: Icons.touch_app_outlined,
              title: 'Middle click by pressing both buttons',
              value: p.middleEmulation,
              onChanged: (v) => _p((p) => p.middleEmulation = v),
            ),
          ]),
          SGroup(title: 'Touchpad', subtitle: pads.isEmpty ? 'No touchpad found: settings apply when one is.' : pads, children: [
            SSwitch(icon: Icons.crop_landscape, title: 'Touchpad', value: p.touchpadEnabled, onChanged: (v) => _p((p) => p.touchpadEnabled = v)),
            SSlider(
              icon: Icons.speed,
              title: 'Pointer speed',
              value: p.touchpadSpeed,
              min: -1,
              max: 1,
              divisions: 20,
              label: speed,
              onChanged: (v) => _p((p) => p.touchpadSpeed = v),
            ),
            SSwitch(
              icon: Icons.touch_app_outlined,
              title: 'Tap to click',
              subtitle: 'Tap with one finger to click, two to right-click, three to middle-click',
              value: p.tapToClick,
              onChanged: (v) => _p((p) => p.tapToClick = v),
            ),
            SSwitch(
              icon: Icons.pan_tool_alt_outlined,
              title: 'Tap and drag',
              subtitle: 'Double-tap and hold to drag things',
              value: p.tapDrag,
              onChanged: (v) => _p((p) => p.tapDrag = v),
            ),
            SSwitch(
              icon: Icons.swap_vert,
              title: 'Reverse scrolling direction',
              subtitle: 'Content follows your fingers ("natural" scrolling)',
              value: p.touchpadNatural,
              onChanged: (v) => _p((p) => p.touchpadNatural = v),
            ),
            SChoice<bool>(
              icon: Icons.unfold_more,
              title: 'Scrolling',
              value: p.twoFingerScroll,
              options: const {true: 'Two fingers', false: 'Right edge'},
              onChanged: (v) => _p((p) => p.twoFingerScroll = v),
            ),
            SChoice<bool>(
              icon: Icons.mouse_outlined,
              title: 'Right-click by pressing',
              value: p.clickFinger,
              options: const {true: 'With two fingers', false: 'The bottom-right corner'},
              onChanged: (v) => _p((p) => p.clickFinger = v),
            ),
            SSwitch(
              icon: Icons.keyboard_alt_outlined,
              title: 'Turn off the touchpad while typing',
              subtitle: 'Off: use the touchpad and keyboard together (games, shortcuts)',
              value: p.disableWhileTyping,
              onChanged: (v) => _p((p) => p.disableWhileTyping = v),
            ),
          ]),
        ]);
      },
    );
  }
}
