import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// A Wi-Fi network seen in the last scan (strongest BSSID per SSID).
class WifiNetwork {
  WifiNetwork({
    required this.ssid,
    required this.signal,
    required this.security,
    required this.inUse,
    required this.bssid,
    required this.channel,
  });

  final String ssid;
  final int signal; // 0..100
  final String security; // '' for open networks, e.g. 'WPA2', 'WPA1 WPA2', 'WPA3'
  final bool inUse;
  final String bssid;
  final String channel;

  bool get secure => security.isNotEmpty && security != '--';
  bool get enterprise => security.contains('802.1X');
}

class NetDevice {
  NetDevice(this.name, this.type, this.state, this.connection);
  final String name;
  final String type; // ethernet, wifi, loopback, ...
  final String state; // connected, disconnected, unavailable, connecting (...)
  final String connection;

  bool get connected => state == 'connected';
  bool get connecting => state.startsWith('connecting');
}

class SavedConnection {
  SavedConnection(this.name, this.uuid, this.type, this.device);
  final String name, uuid, type, device;
  bool get wifi => type.contains('wireless');
}

/// One network adapter and the kernel driver that runs it.
class Adapter {
  Adapter({
    required this.iface,
    required this.type,
    required this.driver,
    required this.product,
    required this.bus,
    required this.proprietary,
  });
  final String iface, type, driver, product, bus;
  final bool proprietary;
}

/// NetworkManager front-end (through nmcli). The kiosk user may manage
/// networks thanks to a polkit rule shipped with NeneOS.
class NetworkService extends ChangeNotifier {
  NetworkService._();
  static final NetworkService I = NetworkService._();

  bool available = false; // nmcli present and NetworkManager answering
  bool networking = true;
  bool wifiEnabled = false;
  bool wifiHardware = false; // a Wi-Fi adapter exists
  String connectivity = 'unknown'; // none, portal, limited, full, unknown
  List<NetDevice> devices = [];
  List<WifiNetwork> wifi = [];
  List<SavedConnection> saved = [];
  bool scanning = false;
  String? connectingTo;
  String? lastError;
  Process? _monitor;
  Timer? _debounce;
  Timer? _poll;
  int _listeners = 0;

  NetDevice? get wifiDevice => devices.where((d) => d.type == 'wifi').firstOrNull;
  NetDevice? get wiredDevice => devices.where((d) => d.type == 'ethernet').firstOrNull;
  NetDevice? get primary => devices.where((d) => d.connected && d.type != 'loopback').firstOrNull;
  bool get online => connectivity == 'full' || connectivity == 'limited' || connectivity == 'portal';
  WifiNetwork? get activeWifi => wifi.where((n) => n.inUse).firstOrNull;
  String? get activeSsid =>
      activeWifi?.ssid ?? (wifiDevice?.connected == true ? wifiDevice!.connection : null);

  Future<void> start() async {
    try {
      final r = await Process.run('nmcli', ['-t', '-f', 'RUNNING', 'general']);
      available = r.exitCode == 0 && '${r.stdout}'.trim() == 'running';
    } catch (_) {
      available = false;
    }
    if (!available) {
      notifyListeners();
      return;
    }
    await refresh();
    // nmcli monitor prints a line for every state change: refresh then.
    try {
      _monitor = await Process.start('nmcli', ['monitor']);
      _monitor!.stdout.transform(utf8.decoder).listen((_) => _scheduleRefresh());
      _monitor!.stderr.drain<void>();
    } catch (_) {}
    // Safety net (signal strength changes, monitor restarts).
    _poll = Timer.periodic(const Duration(seconds: 20), (_) => refresh());
  }

  /// Settings / Quick Settings call this while visible: scan more often.
  void watch() {
    _listeners++;
    if (_listeners == 1 && available) rescan();
  }

  void unwatch() => _listeners = (_listeners - 1).clamp(0, 1 << 20);

  void _scheduleRefresh() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), refresh);
  }

  Future<ProcessResult> _nm(List<String> args, {Duration timeout = const Duration(seconds: 15)}) =>
      Process.run('nmcli', args).timeout(timeout);

  /// Split one line of `nmcli -t` output: ':' separates fields, '\:' and
  /// '\\' are escapes.
  static List<String> splitTerse(String line) {
    final out = <String>[];
    final b = StringBuffer();
    for (var i = 0; i < line.length; i++) {
      final c = line[i];
      if (c == '\\' && i + 1 < line.length) {
        b.write(line[++i]);
      } else if (c == ':') {
        out.add(b.toString());
        b.clear();
      } else {
        b.write(c);
      }
    }
    out.add(b.toString());
    return out;
  }

  Iterable<List<String>> _rows(ProcessResult r) => '${r.stdout}'
      .split('\n')
      .where((l) => l.trim().isNotEmpty)
      .map(splitTerse);

  Future<void> refresh() async {
    if (!available) return;
    try {
      final g = await _nm(['-t', '-f', 'NETWORKING,WIFI-HW,WIFI,CONNECTIVITY', 'general']);
      final gr = _rows(g).firstOrNull;
      if (gr != null && gr.length >= 4) {
        networking = gr[0] == 'enabled';
        wifiHardware = gr[1] == 'enabled' || gr[1] == 'missing' ? gr[1] == 'enabled' : true;
        wifiEnabled = gr[2] == 'enabled';
        connectivity = gr[3];
      }
      final d = await _nm(['-t', '-f', 'DEVICE,TYPE,STATE,CONNECTION', 'device']);
      devices = [
        for (final r in _rows(d))
          if (r.length >= 4) NetDevice(r[0], r[1], r[2].split(' ').first == 'connecting' ? r[2] : r[2].split(' ').first, r[3]),
      ];
      wifiHardware = devices.any((x) => x.type == 'wifi');
      if (wifiHardware && wifiEnabled) await _loadWifi(rescan: false);
      if (!wifiEnabled) wifi = [];
      final c = await _nm(['-t', '-f', 'NAME,UUID,TYPE,DEVICE', 'connection', 'show']);
      saved = [
        for (final r in _rows(c))
          if (r.length >= 4 && r[2] != 'loopback') SavedConnection(r[0], r[1], r[2], r[3]),
      ];
    } catch (_) {}
    // Only tell listeners (the whole shell listens through NeneOS) when
    // something visible changed.
    final sig = [
      networking, wifiEnabled, wifiHardware, connectivity, connectingTo,
      for (final d in devices) '${d.name}/${d.state}/${d.connection}',
      for (final n in wifi) '${n.ssid}/${n.signal ~/ 10}/${n.inUse}',
      for (final c in saved) '${c.uuid}/${c.device}',
    ].join('|');
    if (sig != _sig) {
      _sig = sig;
      notifyListeners();
    }
  }

  String _sig = '';

  Future<void> _loadWifi({required bool rescan}) async {
    final r = await _nm([
      '-t',
      '-f',
      'IN-USE,BSSID,SSID,SIGNAL,SECURITY,CHAN',
      'device',
      'wifi',
      'list',
      '--rescan',
      rescan ? 'yes' : 'no',
    ], timeout: const Duration(seconds: 25));
    final best = <String, WifiNetwork>{};
    for (final row in _rows(r)) {
      if (row.length < 6 || row[2].isEmpty) continue; // hidden networks have no SSID
      final n = WifiNetwork(
        inUse: row[0] == '*',
        bssid: row[1],
        ssid: row[2],
        signal: int.tryParse(row[3]) ?? 0,
        security: row[4] == '--' ? '' : row[4],
        channel: row[5],
      );
      final prev = best[n.ssid];
      if (prev == null || n.inUse || (!prev.inUse && n.signal > prev.signal)) best[n.ssid] = n;
    }
    wifi = best.values.toList()
      ..sort((a, b) {
        if (a.inUse != b.inUse) return a.inUse ? -1 : 1;
        return b.signal.compareTo(a.signal);
      });
  }

  Future<void> rescan() async {
    if (!available || !wifiEnabled || scanning) return;
    scanning = true;
    notifyListeners();
    try {
      await _loadWifi(rescan: true);
    } catch (_) {}
    scanning = false;
    notifyListeners();
  }

  Future<bool> setWifi(bool on) => _act(['radio', 'wifi', on ? 'on' : 'off']);

  /// Airplane mode = every radio off (NetworkManager's "radio all").
  Future<bool> setAirplane(bool on) => _act(['radio', 'all', on ? 'off' : 'on']);

  bool get airplane => wifiHardware && !wifiEnabled;

  bool isSaved(String ssid) => saved.any((c) => c.wifi && c.name == ssid);

  /// Connect to [ssid]. A saved network reconnects without a password.
  Future<bool> connect(String ssid, {String? password, bool hidden = false}) async {
    connectingTo = ssid;
    lastError = null;
    notifyListeners();
    final ok = await _act([
      if (password == null && !hidden && isSaved(ssid)) ...['connection', 'up', 'id', ssid]
      else ...[
        'device', 'wifi', 'connect', ssid,
        if (password != null && password.isNotEmpty) ...['password', password],
        if (hidden) ...['hidden', 'yes'],
      ],
    ], timeout: const Duration(seconds: 60));
    connectingTo = null;
    notifyListeners();
    return ok;
  }

  Future<bool> disconnect(NetDevice d) => _act(['device', 'disconnect', d.name]);
  Future<bool> reconnect(NetDevice d) => _act(['device', 'connect', d.name], timeout: const Duration(seconds: 45));
  Future<bool> forget(String nameOrUuid) => _act(['connection', 'delete', nameOrUuid]);

  Future<bool> _act(List<String> args, {Duration timeout = const Duration(seconds: 20)}) async {
    if (!available) return false;
    try {
      final r = await _nm(['--wait', '${timeout.inSeconds}', ...args], timeout: timeout + const Duration(seconds: 5));
      if (r.exitCode != 0) {
        lastError = _friendly('${r.stderr}'.trim().isEmpty ? '${r.stdout}' : '${r.stderr}');
      }
      await refresh();
      return r.exitCode == 0;
    } on TimeoutException {
      lastError = 'NetworkManager did not answer in time.';
    } catch (e) {
      lastError = '$e';
    }
    await refresh();
    return false;
  }

  static String _friendly(String s) {
    s = s.trim().replaceFirst(RegExp(r'^Error: '), '');
    if (s.contains('Secrets were required') || s.contains('802-11-wireless-security.psk')) {
      return 'Wrong password, or the network needs a password.';
    }
    if (s.contains('No network with SSID')) return 'That network is out of range.';
    return s.split('\n').first;
  }

  /// Network adapters, the driver bound to each, and whether NeneOS switched
  /// it to a proprietary driver (/run/nene/drivers, see /opt/nene/drivers).
  Future<List<Adapter>> adapters() async {
    final prop = <String, String>{};
    try {
      for (final l in await File('/run/nene/drivers').readAsLines()) {
        final p = l.split(' ');
        if (p.length >= 3 && p[2] == 'proprietary') prop[p[0]] = p[1];
      }
    } catch (_) {}
    final out = <Adapter>[];
    try {
      for (final e in Directory('/sys/class/net').listSync()) {
        final name = e.uri.pathSegments.where((s) => s.isNotEmpty).last;
        if (name == 'lo') continue;
        final dev = Directory('${e.path}/device');
        if (!dev.existsSync()) continue;
        String driver = '';
        try {
          driver = Link('${dev.path}/driver').targetSync().split('/').last;
        } catch (_) {}
        final busPath = dev.resolveSymbolicLinksSync();
        final bus = busPath.contains('/usb') ? 'USB' : (busPath.contains('/pci') ? 'PCI' : '');
        final addr = busPath.split('/').last;
        var product = '';
        if (bus == 'PCI') {
          try {
            final r = await Process.run('lspci', ['-mm', '-s', addr]);
            final f = RegExp(r'"([^"]*)"').allMatches('${r.stdout}').map((m) => m.group(1)!).toList();
            if (f.length >= 3) product = '${f[1]} ${f[2]}';
          } catch (_) {}
        } else if (bus == 'USB') {
          try {
            final up = Directory(busPath).parent.path;
            final m = File('$up/manufacturer').existsSync() ? File('$up/manufacturer').readAsStringSync().trim() : '';
            final p = File('$up/product').existsSync() ? File('$up/product').readAsStringSync().trim() : '';
            product = '$m $p'.trim();
          } catch (_) {}
        }
        out.add(Adapter(
          iface: name,
          type: Directory('${e.path}/wireless').existsSync() || Directory('${e.path}/phy80211').existsSync()
              ? 'Wi-Fi'
              : 'Ethernet',
          driver: driver,
          product: product.isEmpty ? name : product,
          bus: bus,
          proprietary: prop.containsKey(addr) || const {'wl', 'r8168', 'r8125'}.contains(driver),
        ));
      }
    } catch (_) {}
    return out;
  }

  @override
  void dispose() {
    _monitor?.kill();
    _poll?.cancel();
    _debounce?.cancel();
    super.dispose();
  }
}

/// 0..4 bars for a signal percentage.
int signalBars(int s) => s >= 75 ? 4 : s >= 55 ? 3 : s >= 35 ? 2 : s >= 15 ? 1 : 0;
