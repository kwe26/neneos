import 'package:material_ui/material_ui.dart';

import '../core/network.dart';
import '../core/os.dart';
import '../core/system_info.dart';

IconData wifiIcon(int signal, {bool noInternet = false}) {
  if (noInternet) return Icons.signal_wifi_statusbar_connected_no_internet_4;
  return switch (signalBars(signal)) {
    4 => Icons.signal_wifi_4_bar,
    3 => Icons.network_wifi_3_bar,
    2 => Icons.network_wifi_2_bar,
    1 => Icons.network_wifi_1_bar,
    _ => Icons.signal_wifi_0_bar,
  };
}

/// The network state as one icon (taskbar tray, Quick Settings).
IconData networkIcon(NetworkService n) {
  if (!n.available) return SystemInfo.online ? Icons.lan_outlined : Icons.portable_wifi_off;
  final p = n.primary;
  final noInternet = n.connectivity == 'limited' || n.connectivity == 'portal' || n.connectivity == 'none';
  if (p != null && p.type == 'wifi') return wifiIcon(n.activeWifi?.signal ?? 70, noInternet: noInternet);
  if (p != null && p.type == 'ethernet') return Icons.lan_outlined;
  if (n.airplane && n.wifiHardware) return Icons.airplanemode_active;
  if (n.wifiHardware && n.wifiEnabled) return Icons.signal_wifi_0_bar;
  return Icons.portable_wifi_off;
}

String networkLabel(NetworkService n) {
  if (!n.available) return SystemInfo.online ? 'Connected' : 'No network connection';
  if (n.connectingTo != null) return 'Connecting to ${n.connectingTo}…';
  final p = n.primary;
  if (p == null) return n.airplane ? 'Airplane mode' : 'Not connected';
  final name = p.type == 'wifi' ? (n.activeSsid ?? p.connection) : 'Wired';
  return switch (n.connectivity) {
    'portal' => '$name · sign-in required',
    'limited' || 'none' => '$name · no internet',
    _ => name,
  };
}

class NetIcon extends StatelessWidget {
  NetIcon({super.key, this.size = 17, this.color});
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: NetworkService.I,
        builder: (context, _) => Tooltip(
          message: networkLabel(NetworkService.I),
          child: Icon(networkIcon(NetworkService.I), size: size, color: color),
        ),
      );
}

/// Asks for a Wi-Fi password, then connects; shows NetworkManager's error.
Future<void> connectWifi(BuildContext context, {WifiNetwork? network, bool hidden = false}) async {
  final net = NetworkService.I;
  if (network != null && (!network.secure || net.isSaved(network.ssid))) {
    final ok = await net.connect(network.ssid);
    if (!ok && context.mounted && network.secure) {
      // saved password no longer works: ask again
      await _askAndConnect(context, network.ssid, network, hidden: false, error: net.lastError);
    } else if (!ok) {
      NeneOS.I.notify('Wi-Fi', net.lastError ?? 'Could not connect', icon: Icons.wifi_off);
    }
    return;
  }
  if (context.mounted) await _askAndConnect(context, network?.ssid, network, hidden: hidden);
}

Future<void> _askAndConnect(BuildContext context, String? ssid, WifiNetwork? network,
    {required bool hidden, String? error}) async {
  final net = NetworkService.I;
  final ssidCtl = TextEditingController(text: ssid ?? '');
  final pwCtl = TextEditingController();
  var obscure = true;
  var busy = false;
  String? err = error;
  await showDialog<void>(
    context: context,
    builder: (c) => StatefulBuilder(builder: (c, set) {
      Future<void> go() async {
        final s = ssidCtl.text.trim();
        if (s.isEmpty) return;
        set(() {
          busy = true;
          err = null;
        });
        final ok = await net.connect(s, password: pwCtl.text, hidden: hidden);
        if (!c.mounted) return;
        if (ok) {
          Navigator.pop(c);
          NeneOS.I.notify('Wi-Fi', 'Connected to $s', icon: Icons.wifi);
        } else {
          set(() {
            busy = false;
            err = net.lastError ?? 'Could not connect';
          });
        }
      }

      final enterprise = network?.enterprise ?? false;
      return AlertDialog(
        title: Row(children: [
          Icon(network == null ? Icons.wifi_find : wifiIcon(network.signal)),
          const SizedBox(width: 12),
          Expanded(child: Text(hidden ? 'Join a hidden network' : 'Connect to ${ssid ?? 'Wi-Fi'}')),
        ]),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (network != null)
              Text('${network.security.isEmpty ? 'Open network' : network.security} · signal ${network.signal}%',
                  style: TextStyle(color: Theme.of(c).colorScheme.onSurfaceVariant)),
            if (enterprise) ...[
              const SizedBox(height: 10),
              const Text('This is an enterprise (802.1X) network. NeneOS can join personal (WPA/WPA2/WPA3) '
                  'networks from here; enterprise networks need a connection profile.'),
            ],
            if (hidden) ...[
              const SizedBox(height: 8),
              TextField(
                controller: ssidCtl,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Network name (SSID)'),
              ),
            ],
            const SizedBox(height: 8),
            TextField(
              controller: pwCtl,
              autofocus: !hidden,
              obscureText: obscure,
              enabled: !busy,
              decoration: InputDecoration(
                labelText: hidden ? 'Password (leave empty for an open network)' : 'Password',
                suffixIcon: IconButton(
                  icon: Icon(obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                  onPressed: () => set(() => obscure = !obscure),
                ),
              ),
              onSubmitted: (_) => go(),
            ),
            if (busy) ...[
              const SizedBox(height: 14),
              const LinearProgressIndicator(),
            ],
            if (err != null) ...[
              const SizedBox(height: 12),
              Text(err!, style: TextStyle(color: Theme.of(c).colorScheme.error)),
            ],
          ]),
        ),
        actions: [
          TextButton(onPressed: busy ? null : () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: busy ? null : go, child: const Text('Connect')),
        ],
      );
    }),
  );
}

/// Wi-Fi networks in range with connect / disconnect / forget.
class WifiList extends StatefulWidget {
  WifiList({super.key, this.compact = false, this.maxItems});
  final bool compact;
  final int? maxItems;

  @override
  State<WifiList> createState() => _WifiListState();
}

class _WifiListState extends State<WifiList> {
  final net = NetworkService.I;

  @override
  void initState() {
    super.initState();
    net.watch();
  }

  @override
  void dispose() {
    net.unwatch();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: net,
      builder: (context, _) {
        if (!net.available) {
          return ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('NetworkManager is not running'),
            dense: widget.compact,
          );
        }
        if (!net.wifiHardware) {
          return ListTile(
            leading: const Icon(Icons.wifi_off),
            title: const Text('No Wi-Fi adapter found'),
            subtitle: widget.compact ? null : const Text('Plug in a USB Wi-Fi adapter, or see Adapters & drivers below.'),
            dense: widget.compact,
          );
        }
        if (!net.wifiEnabled) {
          return ListTile(
            leading: const Icon(Icons.wifi_off),
            title: const Text('Wi-Fi is off'),
            dense: widget.compact,
            trailing: TextButton(onPressed: () => net.setWifi(true), child: const Text('Turn on')),
          );
        }
        var list = net.wifi;
        if (widget.maxItems != null && list.length > widget.maxItems!) list = list.sublist(0, widget.maxItems);
        return Column(mainAxisSize: MainAxisSize.min, children: [
          if (net.scanning) const LinearProgressIndicator(minHeight: 2),
          if (list.isEmpty)
            ListTile(
              dense: widget.compact,
              leading: const Icon(Icons.wifi_find),
              title: Text(net.scanning ? 'Searching for networks…' : 'No networks found'),
            ),
          for (final n in list) _row(n, scheme),
        ]);
      },
    );
  }

  Widget _row(WifiNetwork n, ColorScheme scheme) {
    final connecting = net.connectingTo == n.ssid;
    final saved = net.isSaved(n.ssid);
    return ListTile(
      dense: widget.compact,
      visualDensity: widget.compact ? VisualDensity.compact : null,
      leading: Stack(clipBehavior: Clip.none, children: [
        Icon(wifiIcon(n.signal), color: n.inUse ? scheme.primary : null),
        if (n.secure)
          Positioned(right: -4, bottom: -2, child: Icon(Icons.lock, size: 11, color: scheme.onSurfaceVariant)),
      ]),
      title: Text(n.ssid, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: n.inUse ? FontWeight.w600 : null)),
      subtitle: Text(
        connecting
            ? 'Connecting…'
            : n.inUse
                ? (net.online ? 'Connected' : 'Connected, no internet')
                : [if (saved) 'Saved', n.secure ? 'Secured' : 'Open', if (!widget.compact) n.security].where((s) => s.isNotEmpty).join(' · '),
      ),
      trailing: connecting
          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
          : n.inUse
              ? (widget.compact
                  ? null
                  : Row(mainAxisSize: MainAxisSize.min, children: [
                      TextButton(onPressed: () => net.disconnect(net.wifiDevice!), child: const Text('Disconnect')),
                      if (saved) TextButton(onPressed: () => net.forget(n.ssid), child: const Text('Forget')),
                    ]))
              : (!widget.compact && saved
                  ? TextButton(onPressed: () => net.forget(n.ssid), child: const Text('Forget'))
                  : null),
      onTap: connecting || n.inUse ? null : () => connectWifi(context, network: n),
    );
  }
}
