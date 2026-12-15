import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

/// A filesystem on a disk: an internal partition or a USB stick, SD card,
/// external drive, CD/DVD.
class Volume {
  Volume({
    required this.device,
    required this.disk,
    required this.label,
    required this.size,
    required this.fstype,
    required this.mountpoint,
    required this.external,
    required this.optical,
    required this.readOnly,
  });

  final String device; // /dev/sdb1
  final String disk; // /dev/sdb, for power-off
  final String label;
  final int size;
  final String fstype;
  final String? mountpoint;
  final bool external, optical, readOnly;

  bool get mounted => mountpoint != null;

  IconData get icon => optical
      ? Icons.album_outlined
      : external
          ? Icons.usb_outlined
          : Icons.storage_outlined;

  String get sizeText {
    const u = ['B', 'KB', 'MB', 'GB', 'TB'];
    var s = size.toDouble();
    var i = 0;
    while (s >= 1000 && i < u.length - 1) {
      s /= 1000;
      i++;
    }
    return '${s < 10 && i > 0 ? s.toStringAsFixed(1) : s.round()} ${u[i]}';
  }
}

/// Disks the user can open in Files: listed with lsblk, mounted and ejected
/// through udisks2 (as the session user; polkit: 50-nene-disks.rules), so
/// they appear under /media/<user>/<label>. Polls while Files is open.
class DiskService extends ChangeNotifier {
  DiskService._();
  static final DiskService I = DiskService._();

  List<Volume> volumes = const [];
  bool _scanned = false;

  /// A USB stick / SD card was plugged in (true) or removed (false).
  static void Function(bool plugged)? onHotplug;
  final Set<String> busy = {};
  Timer? _timer;
  int _users = 0;
  String _last = '';

  /// Partition types that are never user data (EFI system, BIOS boot,
  /// Microsoft reserved, Windows recovery).
  static const _systemParts = {
    'c12a7328-f81f-11d2-ba4b-00a0c93ec93b',
    '21686148-6449-6e6f-744e-656564454649',
    'e3c9e316-0b5c-4db8-817d-f92df00215ae',
    'de94bba4-06d1-4d40-a16a-bfd50179d6ac',
    '0xef',
  };
  static const _skipFs = {'swap', 'squashfs', 'crypto_LUKS', 'LVM2_member', 'linux_raid_member', 'zfs_member', 'BitLocker'};

  void attach() {
    if (_users++ == 0) {
      refresh();
      _timer = Timer.periodic(const Duration(seconds: 3), (_) => refresh());
    }
  }

  void detach() {
    if (--_users <= 0) {
      _users = 0;
      _timer?.cancel();
      _timer = null;
    }
  }

  Future<void> refresh() async {
    try {
      final r = await Process.run('lsblk', [
        '-J', '-l', '-b',
        '-o', 'NAME,PATH,SIZE,TYPE,FSTYPE,LABEL,PARTLABEL,PARTTYPE,MOUNTPOINTS,RM,HOTPLUG,TRAN,MODEL,PKNAME,RO',
      ]);
      final out = r.stdout as String;
      if (r.exitCode != 0 || out == _last) return;
      _last = out;
      final devs = ((jsonDecode(out) as Map)['blockdevices'] as List).cast<Map<String, dynamic>>();
      final byName = {for (final d in devs) d['name'] as String: d};
      final list = <Volume>[];
      for (final d in devs) {
        final type = d['type'] as String? ?? '';
        final fs = d['fstype'] as String?;
        if (fs == null || fs.isEmpty || _skipFs.contains(fs)) continue;
        if (type != 'part' && type != 'disk' && type != 'rom' && type != 'crypt') continue;
        if ((d['name'] as String).startsWith('zram') || (d['name'] as String).startsWith('loop') || RegExp(r'^fd[0-9]').hasMatch(d['name'] as String)) continue;
        if (_systemParts.contains((d['parttype'] as String?)?.toLowerCase())) continue;
        final parent = byName[d['pkname']] ?? d;
        final mps = ((d['mountpoints'] as List?) ?? const []).whereType<String>().toList();
        // the system itself and the live boot medium
        if (mps.any((m) => m == '/' || m.startsWith('/boot') || m.startsWith('/run/live') || m == '[SWAP]')) continue;
        if (mps.any((m) => m.startsWith('/usr') || m.startsWith('/var') || m.startsWith('/snap'))) continue;
        final size = (d['size'] as num?)?.toInt() ?? 0;
        if (size < 1 << 20) continue;
        final rm = d['rm'] == true || parent['rm'] == true;
        final hot = d['hotplug'] == true || parent['hotplug'] == true;
        final tran = (parent['tran'] as String?) ?? '';
        final external = rm || hot || tran == 'usb' || tran == 'mmc' || tran == 'ieee1394';
        final optical = type == 'rom';
        final model = ((parent['model'] as String?) ?? '').trim();
        String label = ((d['label'] as String?) ?? (d['partlabel'] as String?) ?? '').trim();
        if (label.isEmpty) {
          final sz = Volume(device: '', disk: '', label: '', size: size, fstype: '', mountpoint: null, external: false, optical: false, readOnly: false).sizeText;
          label = optical ? 'CD/DVD' : external ? (model.isNotEmpty ? '$model ($sz)' : '$sz drive') : '$sz volume';
        }
        list.add(Volume(
          device: d['path'] as String,
          disk: parent['path'] as String? ?? d['path'] as String,
          label: label,
          size: size,
          fstype: fs,
          mountpoint: mps.isEmpty ? null : mps.first,
          external: external,
          optical: optical,
          readOnly: d['ro'] == true,
        ));
      }
      // internal disks first, then external, each by name
      list.sort((a, b) => a.external != b.external ? (a.external ? 1 : -1) : a.device.compareTo(b.device));
      final before = volumes.where((v) => v.external).map((v) => v.disk).toSet();
      final after = list.where((v) => v.external).map((v) => v.disk).toSet();
      if (_scanned && onHotplug != null) {
        if (after.difference(before).isNotEmpty) onHotplug!(true);
        if (before.difference(after).isNotEmpty) onHotplug!(false);
      }
      _scanned = true;
      volumes = list;
      notifyListeners();
    } catch (_) {}
  }

  /// Mount (if needed) and return the mount point, or throw a message.
  Future<String> mount(Volume v) async {
    if (v.mountpoint != null) return v.mountpoint!;
    busy.add(v.device);
    notifyListeners();
    try {
      final r = await Process.run('udisksctl', ['mount', '-b', v.device, '--no-user-interaction']);
      if (r.exitCode != 0) throw _clean(r.stderr as String, 'Couldn’t open ${v.label}');
      // "Mounted /dev/sdb1 at /media/webos/STICK"
      final m = RegExp(r' at (.+?)\.?$').firstMatch((r.stdout as String).trim());
      _last = '';
      await refresh();
      return m?.group(1) ?? volumes.firstWhere((x) => x.device == v.device).mountpoint!;
    } finally {
      busy.remove(v.device);
      notifyListeners();
    }
  }

  /// Unmount; external drives are then powered off so they can be unplugged.
  Future<void> eject(Volume v) async {
    busy.add(v.device);
    notifyListeners();
    try {
      if (v.mountpoint != null) {
        final r = await Process.run('udisksctl', ['unmount', '-b', v.device, '--no-user-interaction']);
        if (r.exitCode != 0) {
          throw _clean(r.stderr as String, 'Couldn’t eject ${v.label}').contains('busy')
              ? '${v.label} is in use. Close the files and apps using it, then try again.'
              : _clean(r.stderr as String, 'Couldn’t eject ${v.label}');
        }
      }
      if (v.external && !v.optical) {
        // only once nothing else on that drive is mounted
        final others = volumes.where((x) => x.disk == v.disk && x.device != v.device && x.mounted);
        if (others.isEmpty) await Process.run('udisksctl', ['power-off', '-b', v.disk, '--no-user-interaction']);
      } else if (v.optical) {
        await Process.run('eject', [v.disk]);
      }
      _last = '';
      await refresh();
    } finally {
      busy.remove(v.device);
      notifyListeners();
    }
  }

  static String _clean(String err, String fallback) {
    final line = err.trim().split('\n').where((l) => l.trim().isNotEmpty).lastOrNull ?? '';
    final msg = line.replaceFirst(RegExp(r'^Error [a-z]+ing [^:]+: '), '').replaceFirst(RegExp(r'^GDBus\.Error:[\w.]+: '), '');
    return msg.isEmpty ? fallback : msg;
  }
}
