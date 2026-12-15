import 'package:material_ui/material_ui.dart';

import '../core/backlight.dart';
import '../core/os.dart';
import '../core/network.dart';
import 'network_ui.dart';
import 'taskbar.dart';
import 'widgets.dart';

class QuickSettingsLayer extends StatelessWidget {
  QuickSettingsLayer({super.key});

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    const w = 380.0;
    final maxH = MediaQuery.sizeOf(context).height - kTaskbarHeight - 24;
    return AnimatedPositioned(
      duration: os.anim(200),
      curve: Curves.easeOutCubic,
      right: 10,
      width: w,
      bottom: os.quickOpen ? kTaskbarHeight + 6 : -maxH - 40,
      child: AnimatedOpacity(
        duration: os.anim(150),
        opacity: os.quickOpen ? 1 : 0,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxH),
          child: os.quickOpen ? _QuickSettings() : const SizedBox(),
        ),
      ),
    );
  }
}

class _QuickSettings extends StatelessWidget {
  _QuickSettings();

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    final p = os.prefs;
    final theme = Theme.of(context);
    return Material(
      type: MaterialType.transparency,
      child: GlassPanel(
        radius: 20,
        padding: const EdgeInsets.all(16),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ValueListenableBuilder<DateTime>(
                valueListenable: os.clock,
                builder: (_, t, _) => Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(formatTime(t, seconds: false), style: theme.textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w300)),
                    const SizedBox(width: 12),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(formatLongDate(t), style: theme.textTheme.bodyMedium),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              GridView.count(
                crossAxisCount: 3,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 1.35,
                children: [
                  _Toggle(icon: Icons.dark_mode_outlined, label: 'Dark mode', on: p.darkMode, onTap: () => os.updatePrefs((x) => x.darkMode = !x.darkMode)),
                  _Toggle(icon: Icons.nightlight_outlined, label: 'Night light', on: p.nightLight, onTap: () => os.updatePrefs((x) => x.nightLight = !x.nightLight)),
                  _Toggle(icon: Icons.do_not_disturb_on_outlined, label: 'Focus', on: p.dnd, onTap: () => os.updatePrefs((x) => x.dnd = !x.dnd)),
                  _Toggle(
                    icon: Icons.terminal,
                    label: 'Linux apps',
                    on: os.x11.enabled,
                    busy: os.x11.busy,
                    onTap: () => os.x11.enabled ? os.disableLinuxApps() : os.enableLinuxApps(),
                  ),
                  if (os.net.available && os.net.wifiHardware) ...[
                    _Toggle(
                      icon: os.net.wifiEnabled ? Icons.wifi : Icons.wifi_off,
                      label: os.net.wifiEnabled ? (os.net.activeSsid ?? 'Wi-Fi') : 'Wi-Fi',
                      on: os.net.wifiEnabled,
                      onTap: () => os.net.setWifi(!os.net.wifiEnabled),
                    ),
                    _Toggle(
                      icon: Icons.airplanemode_active,
                      label: 'Airplane mode',
                      on: os.net.airplane,
                      onTap: () => os.net.setAirplane(!os.net.airplane),
                    ),
                  ],
                  _Toggle(icon: Icons.grid_view, label: 'Snap', on: p.snapEnabled, onTap: () => os.updatePrefs((x) => x.snapEnabled = !x.snapEnabled)),
                  _Toggle(icon: Icons.blur_on, label: 'Transparency', on: p.transparency, onTap: () => os.updatePrefs((x) => x.transparency = !x.transparency)),
                ],
              ),
              const SizedBox(height: 14),
              // the laptop's backlight if it has one, else dim the picture
              ListenableBuilder(
                listenable: Backlight.I,
                builder: (_, _) => Backlight.I.available
                    ? _SliderRow(
                        icon: Icons.brightness_6_outlined,
                        value: Backlight.I.level,
                        min: 0.01,
                        onChanged: Backlight.I.set,
                      )
                    : _SliderRow(
                        icon: Icons.brightness_6_outlined,
                        value: p.brightness,
                        min: 0.3,
                        onChanged: (v) => os.updatePrefs((x) => x.brightness = v),
                      ),
              ),
              _SliderRow(
                icon: p.muted ? Icons.volume_off_outlined : Icons.volume_up_outlined,
                value: p.muted ? 0 : p.volume,
                onIcon: () => os.updatePrefs((x) => x.muted = !x.muted),
                onChanged: (v) {
                  os.updatePrefs((x) {
                    x.volume = v;
                    x.muted = false;
                  });
                  os.volumeFeedback();
                },
              ),
              const SizedBox(height: 8),
              _NetworkLine(),
              if (os.notificationLog.isNotEmpty) ...[
                const Divider(height: 24),
                Row(children: [
                  Text('Notifications', style: theme.textTheme.titleSmall),
                  const Spacer(),
                  TextButton(
                    onPressed: () {
                      os.notificationLog.clear();
                      os.updatePrefs((_) {});
                    },
                    child: const Text('Clear all'),
                  ),
                ]),
                for (final t in os.notificationLog.take(5))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(t.icon, size: 20),
                    title: Text(t.title),
                    subtitle: t.body.isEmpty ? null : Text(t.body, maxLines: 2, overflow: TextOverflow.ellipsis),
                    trailing: Text(formatTime(t.time, seconds: false), style: theme.textTheme.bodySmall),
                  ),
              ],
              const Divider(height: 24),
              Row(
                children: [
                  UserAvatar(os.user, size: 34),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(os.user?.displayName ?? '', style: theme.textTheme.titleSmall),
                        Text(os.sys.deviceName, style: theme.textTheme.bodySmall),
                      ],
                    ),
                  ),
                  IconButton(tooltip: 'Lock', onPressed: os.lock, icon: const Icon(Icons.lock_outline)),
                  IconButton(
                    tooltip: 'Settings',
                    onPressed: () {
                      os.toggleQuick(false);
                      os.openApp('settings');
                    },
                    icon: const Icon(Icons.settings_outlined),
                  ),
                  IconButton(tooltip: 'Shut down', onPressed: () => os.power('poweroff'), icon: const Icon(Icons.power_settings_new)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Toggle extends StatelessWidget {
  const _Toggle({required this.icon, required this.label, required this.on, required this.onTap, this.busy = false});
  final IconData icon;
  final String label;
  final bool on;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: on ? scheme.primary : scheme.onSurface.withValues(alpha: 0.07),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: busy ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              busy
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Icon(icon, size: 20, color: on ? scheme.onPrimary : scheme.onSurface),
              Text(label, style: TextStyle(fontSize: 12, color: on ? scheme.onPrimary : scheme.onSurface)),
            ],
          ),
        ),
      ),
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({required this.icon, required this.value, required this.onChanged, this.min = 0, this.onIcon});
  final IconData icon;
  final double value;
  final double min;
  final ValueChanged<double> onChanged;
  final VoidCallback? onIcon;

  @override
  Widget build(BuildContext context) {
    return Row(children: [
      IconButton(onPressed: onIcon, icon: Icon(icon, size: 20)),
      Expanded(child: Slider(value: value.clamp(min, 1.0), min: min, onChanged: onChanged)),
    ]);
  }
}

class _NetworkLine extends StatefulWidget {
  @override
  State<_NetworkLine> createState() => _NetworkLineState();
}

/// Current connection; expands into a compact Wi-Fi picker.
class _NetworkLineState extends State<_NetworkLine> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final net = NetworkService.I;
    return ListenableBuilder(
      listenable: net,
      builder: (context, _) {
        final canPick = net.available && net.wifiHardware;
        return Column(mainAxisSize: MainAxisSize.min, children: [
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: canPick ? () => setState(() => _open = !_open) : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(children: [
                const SizedBox(width: 12),
                Icon(networkIcon(net), size: 18),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(networkLabel(net),
                      overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodyMedium),
                ),
                if (canPick) Icon(_open ? Icons.expand_less : Icons.chevron_right, size: 20),
                const SizedBox(width: 6),
              ]),
            ),
          ),
          if (_open && canPick)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 230),
              child: SingleChildScrollView(child: WifiList(compact: true, maxItems: 12)),
            ),
        ]);
      },
    );
  }
}
