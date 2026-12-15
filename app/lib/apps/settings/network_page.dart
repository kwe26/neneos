import 'package:material_ui/material_ui.dart';

import '../../core/network.dart';
import '../../core/system_info.dart';
import '../../shell/network_ui.dart';
import 'common.dart';

class NetworkPage extends StatefulWidget {
  NetworkPage({super.key});

  @override
  State<NetworkPage> createState() => _NetworkPageState();
}

class _NetworkPageState extends State<NetworkPage> {
  final net = NetworkService.I;
  late Future<List<Map<String, String>>> _ifs = SystemInfo.networkInterfaces();
  late Future<List<Adapter>> _adapters = net.adapters();

  void _reload() {
    setState(() {
      _ifs = SystemInfo.networkInterfaces();
      _adapters = net.adapters();
    });
    net.refresh();
    net.rescan();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: net,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        final p = net.primary;
        final conn = switch (net.connectivity) {
          'full' => 'Internet access',
          'limited' => 'Connected, no internet access',
          'portal' => 'Sign-in required (captive portal)',
          'none' => 'No internet access',
          _ => 'Connectivity unknown',
        };
        return Column(children: [
          SGroup(title: 'Status', children: [
            ListTile(
              leading: Icon(networkIcon(net), size: 36, color: p != null ? scheme.primary : null),
              title: Text(networkLabel(net)),
              subtitle: Text(net.available
                  ? '$conn · host name ${SystemInfo.hostname}'
                  : 'NetworkManager is not running · host name ${SystemInfo.hostname}'),
              trailing: IconButton(tooltip: 'Refresh', onPressed: _reload, icon: const Icon(Icons.refresh)),
            ),
          ]),
          if (net.available) ...[
            SGroup(
              title: 'Wi-Fi',
              children: [
                if (net.wifiHardware) ...[
                  SSwitch(
                    icon: Icons.wifi,
                    title: 'Wi-Fi',
                    value: net.wifiEnabled,
                    onChanged: (v) => net.setWifi(v),
                  ),
                  SSwitch(
                    icon: Icons.airplanemode_active,
                    title: 'Airplane mode',
                    subtitle: 'Turns off every wireless radio',
                    value: net.airplane,
                    onChanged: (v) => net.setAirplane(v),
                  ),
                ],
                WifiList(),
                if (net.wifiHardware && net.wifiEnabled)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                    child: Row(children: [
                      TextButton.icon(
                        onPressed: net.scanning ? null : net.rescan,
                        icon: const Icon(Icons.radar, size: 18),
                        label: const Text('Scan again'),
                      ),
                      TextButton.icon(
                        onPressed: () => connectWifi(context, hidden: true),
                        icon: const Icon(Icons.wifi_find, size: 18),
                        label: const Text('Join hidden network…'),
                      ),
                    ]),
                  ),
              ],
            ),
            SGroup(title: 'Wired', children: [
              if (net.devices.where((d) => d.type == 'ethernet').isEmpty)
                const ListTile(leading: Icon(Icons.settings_ethernet), title: Text('No wired adapter')),
              for (final d in net.devices.where((d) => d.type == 'ethernet'))
                ListTile(
                  leading: Icon(Icons.settings_ethernet, color: d.connected ? scheme.primary : null),
                  title: Text('Ethernet (${d.name})'),
                  subtitle: Text(switch (d.state) {
                    'connected' => 'Connected · ${d.connection}',
                    'unavailable' => 'Cable unplugged',
                    'disconnected' => 'Disconnected',
                    _ => d.state,
                  }),
                  trailing: d.state == 'unavailable'
                      ? null
                      : TextButton(
                          onPressed: () => d.connected ? net.disconnect(d) : net.reconnect(d),
                          child: Text(d.connected ? 'Disconnect' : 'Connect'),
                        ),
                ),
            ]),
            if (net.saved.isNotEmpty)
              SGroup(title: 'Saved networks', children: [
                for (final c in net.saved)
                  ListTile(
                    leading: Icon(c.wifi ? Icons.wifi : Icons.settings_ethernet),
                    title: Text(c.name),
                    subtitle: Text(c.device.isNotEmpty ? 'In use on ${c.device}' : (c.wifi ? 'Wi-Fi' : 'Wired')),
                    trailing: TextButton(onPressed: () => net.forget(c.uuid), child: const Text('Forget')),
                  ),
              ]),
          ],
          FutureBuilder<List<Adapter>>(
            future: _adapters,
            builder: (context, snap) => SGroup(
              title: 'Adapters & drivers',
              subtitle: 'Broadcom Wi-Fi chips supported by the proprietary "wl" driver use it automatically; '
                  'Realtek Ethernet cards use the vendor r8168/r8125 driver when the built-in one can\'t run them. '
                  'Boot with nene.drivers=open or nene.drivers=proprietary to override.',
              children: [
                if ((snap.data ?? const []).isEmpty)
                  const ListTile(leading: Icon(Icons.memory), title: Text('No network hardware found')),
                for (final a in snap.data ?? const <Adapter>[])
                  ListTile(
                    leading: Icon(a.type == 'Wi-Fi' ? Icons.wifi : Icons.settings_ethernet),
                    title: Text(a.product, overflow: TextOverflow.ellipsis),
                    subtitle: Text('${a.iface} · ${a.type}${a.bus.isEmpty ? '' : ' · ${a.bus}'} · driver ${a.driver.isEmpty ? 'none' : a.driver}'),
                    trailing: a.proprietary
                        ? Chip(label: const Text('Proprietary'), visualDensity: VisualDensity.compact)
                        : Chip(label: const Text('Open source'), visualDensity: VisualDensity.compact),
                  ),
              ],
            ),
          ),
          FutureBuilder<List<Map<String, String>>>(
            future: _ifs,
            builder: (context, snap) => SGroup(title: 'Interfaces', children: [
              for (final i in snap.data ?? const <Map<String, String>>[])
                ExpansionTile(
                  leading: Icon(i['type'] == 'Wi-Fi' ? Icons.wifi : (i['type'] == 'Loopback' ? Icons.loop : Icons.settings_ethernet)),
                  title: Text('${i['name']} · ${i['type']}'),
                  subtitle: Text(i['state'] == 'up' ? 'Up' : (i['state'] == 'unknown' ? 'Unknown' : 'Down')),
                  children: [
                    SInfo(title: 'IP addresses', value: (i['addresses'] ?? '').isEmpty ? '—' : i['addresses']!),
                    SInfo(title: 'Physical address (MAC)', value: i['mac'] ?? ''),
                    SInfo(title: 'MTU', value: i['mtu'] ?? ''),
                  ],
                ),
            ]),
          ),
        ]);
      },
    );
  }
}
