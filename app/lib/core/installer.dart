import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

/// How this NeneOS was started (see /opt/nene/nene-installer).
enum BootMode { live, recovery, update, installed }

class DiskPart {
  DiskPart(Map<String, dynamic> j)
      : path = j['path'] as String,
        n = (j['n'] as num?)?.toInt() ?? 0,
        size = (j['size'] as num?)?.toInt() ?? 0,
        start = (j['start'] as num?)?.toInt() ?? 0,
        fstype = j['fstype'] as String? ?? '',
        label = j['label'] as String? ?? '',
        parttype = j['parttype'] as String? ?? '',
        mounted = j['mounted'] as bool? ?? false;

  final String path, fstype, label, parttype;
  final int n, size, start; // start in sectors
  final bool mounted;

  bool get isEsp => parttype == 'c12a7328-f81f-11d2-ba4b-00a0c93ec93b' || parttype == '0xef';
  bool get isBiosBoot => parttype == '21686148-6449-6e6f-744e-656564454649';
  bool get isWindows => fstype == 'ntfs' || fstype == 'BitLocker';
  bool get isSwap => fstype == 'swap';

  String get name => path.split('/').last;

  String get describe {
    if (isEsp) return 'EFI system';
    if (isBiosBoot) return 'BIOS boot';
    if (label == 'NENE-ROOT') return 'NeneOS';
    if (label == 'NENE-RECOVERY') return 'NeneOS recovery';
    final what = switch (fstype) {
      'ntfs' => 'Windows (NTFS)',
      'BitLocker' => 'Windows (BitLocker)',
      'vfat' => 'FAT32',
      'exfat' => 'exFAT',
      'ext4' => 'Linux (ext4)',
      'btrfs' => 'Linux (btrfs)',
      'xfs' => 'Linux (XFS)',
      'swap' => 'Linux swap',
      '' => 'Unformatted',
      _ => fstype,
    };
    return label.isNotEmpty ? '$label · $what' : what;
  }
}

class Disk {
  Disk(Map<String, dynamic> j)
      : path = j['path'] as String,
        size = (j['size'] as num?)?.toInt() ?? 0,
        model = j['model'] as String? ?? '',
        tran = j['tran'] as String? ?? '',
        removable = j['removable'] as bool? ?? false,
        pttype = j['pttype'] as String? ?? '',
        readonly = j['readonly'] as bool? ?? false,
        bootMedium = j['bootMedium'] as bool? ?? false,
        sector = (j['sector'] as num?)?.toInt() ?? 512,
        parts = [for (final p in (j['parts'] as List? ?? const [])) DiskPart(p as Map<String, dynamic>)]
          ..sort((a, b) => a.start.compareTo(b.start)),
        free = [
          for (final f in (j['free'] as List? ?? const []))
            (((f as List)[0] as num).toInt(), (f[1] as num).toInt())
        ];

  final String path, model, tran, pttype;
  final int size, sector;
  final bool removable, readonly, bootMedium;
  final List<DiskPart> parts;
  final List<(int, int)> free; // byte ranges

  String get name => path.split('/').last;
  int get largestFree => free.fold(0, (m, f) => f.$2 - f.$1 > m ? f.$2 - f.$1 : m);
  bool get hasWindows => parts.any((p) => p.isWindows);
  String get title => model.isNotEmpty ? model : (removable ? 'Removable disk' : 'Disk');
  IconData get icon => removable || tran == 'usb' ? Icons.usb : (tran == 'nvme' ? Icons.memory : Icons.storage);
}

class NeneInstall {
  NeneInstall(Map<String, dynamic> j)
      : root = j['root'] as String,
        disk = j['disk'] as String,
        version = j['version'] as String? ?? '?',
        build = j['build'] as String? ?? '',
        info = (j['install'] as Map?)?.cast<String, dynamic>() ?? const {},
        backups = [for (final b in (j['backups'] as List? ?? const [])) (b as Map).cast<String, dynamic>()];
  final String root, disk, version, build;
  final Map<String, dynamic> info;

  /// System backups taken before Advanced Terminal sessions (newest first).
  final List<Map<String, dynamic>> backups;
  String? get rootUuid => info['root_uuid'] as String?;
  bool get hasRecovery => info['recovery'] != null;
}

class ProbeResult {
  ProbeResult(Map<String, dynamic> j)
      : mode = BootMode.values.firstWhere((m) => m.name == j['mode'], orElse: () => BootMode.installed),
        efi = j['efi'] as bool? ?? false,
        version = (j['running'] as Map?)?['VERSION'] as String? ?? '',
        build = (j['running'] as Map?)?['BUILD'] as String? ?? '',
        neededRoot = ((j['image'] as Map?)?['neededRoot'] as num?)?.toInt() ?? 0,
        recoverySize = ((j['image'] as Map?)?['recoverySize'] as num?)?.toInt() ?? 0,
        imageSize = ((j['image'] as Map?)?['image'] as num?)?.toInt() ?? 0,
        imageError = j['imageError'] as String?,
        disks = [for (final d in (j['disks'] as List? ?? const [])) Disk(d as Map<String, dynamic>)],
        installs = [for (final i in (j['installs'] as List? ?? const [])) NeneInstall(i as Map<String, dynamic>)],
        install = (j['install'] as Map?)?.cast<String, dynamic>(),
        staged = (j['staged'] as Map?)?.cast<String, dynamic>();

  final BootMode mode;
  final bool efi;
  final String version, build;
  final int neededRoot, recoverySize, imageSize;
  final String? imageError;
  final List<Disk> disks;
  final List<NeneInstall> installs;
  final Map<String, dynamic>? install; // installed: /etc/nene/install.json
  final Map<String, dynamic>? staged; // installed: an update waiting for restart
}

/// One run of the installer helper, with its progress.
class InstallJob extends ChangeNotifier {
  InstallJob(this.title);
  final String title;
  double progress = 0;
  String status = 'Starting…';
  String? error;
  String? result;
  bool done = false;
  final List<String> log = [];

  bool get ok => done && error == null;

  void changed() => notifyListeners();
}

/// Talks to /opt/nene/nene-installer, which runs as root behind
/// /run/nene-installer.sock (nene-installer.socket; the kiosk session is
/// sandboxed without setuid, so no sudo/pkexec). One request per connection:
/// a JSON list of arguments, answered with the helper's output lines.
class InstallerService {
  static const helper = '/opt/nene/nene-installer';

  static const socketPath = '/run/nene-installer.sock';

  static bool get available => File(helper).existsSync();

  /// Send one request; the helper's output, line by line.
  static Stream<String> request(List<String> args) async* {
    final sock = await Socket.connect(InternetAddress(socketPath, type: InternetAddressType.unix), 0);
    sock.write('${jsonEncode(args)}\n');
    await sock.flush();
    yield* sock.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter());
  }

  /// Run a short command and return all of its output.
  static Future<List<String>> call(List<String> args) => request(args).toList();

  static String get _cmdline {
    try {
      return File('/proc/cmdline').readAsStringSync();
    } catch (_) {
      return '';
    }
  }

  static BootMode get bootMode {
    final c = _cmdline;
    if (!c.contains('boot=live')) return BootMode.installed;
    if (c.contains('nene.update')) return BootMode.update;
    if (c.contains('nene.recovery')) return BootMode.recovery;
    return BootMode.live;
  }

  /// Started with "Install NeneOS" from the boot menu.
  static bool get installRequested => _cmdline.contains('nene.install');

  /// nene.root=UUID: the installation recovery / update belongs to.
  static String? get targetUuid => RegExp(r'nene\.root=(\S+)').firstMatch(_cmdline)?.group(1);

  /// An update boot that failed (nene-update-boot left a note).
  static String? get updateFailure {
    final f = File('/run/nene-update-failed');
    return f.existsSync() ? f.readAsStringSync().replaceFirst('ERROR ', '').trim() : null;
  }

  static Future<ProbeResult> probe() async {
    final List<String> lines;
    try {
      lines = await call(['probe']);
    } on SocketException catch (e) {
      throw 'The installer service isn’t running (${e.osError?.message ?? e.message}).';
    }
    final err = lines.where((l) => l.startsWith('ERROR ')).firstOrNull;
    final json = lines.where((l) => l.startsWith('{')).lastOrNull;
    if (err != null || json == null) throw err?.substring(6) ?? 'The installer couldn’t start';
    return ProbeResult(jsonDecode(json) as Map<String, dynamic>);
  }

  static InstallJob run(String title, List<String> args) {
    final job = InstallJob(title);
    () async {
      try {
        await for (final line in request(args)) {
          job.log.add(line);
          if (job.log.length > 400) job.log.removeAt(0);
          if (line.startsWith('PROGRESS ')) {
            final m = RegExp(r'^PROGRESS (\d+) ?(.*)$').firstMatch(line);
            if (m != null) {
              job.progress = int.parse(m.group(1)!) / 100;
              job.status = m.group(2)!.isEmpty ? job.status : m.group(2)!;
            }
          } else if (line.startsWith('ERROR ')) {
            job.error = line.substring(6);
          } else if (line.startsWith('DONE')) {
            job.result = line.length > 5 ? line.substring(5) : '';
          }
          job.changed();
        }
        if (job.result == null && job.error == null) job.error = 'The installer stopped unexpectedly. See /var/log/nene-installer.log.';
      } catch (e) {
        job.error = '$e';
      }
      job.done = true;
      job.changed();
    }();
    return job;
  }

  static String size(int b) {
    if (b >= 1000 * 1000 * 1000) return '${(b / 1e9).toStringAsFixed(b >= 1e11 ? 0 : 1)} GB';
    if (b >= 1000 * 1000) return '${(b / 1e6).round()} MB';
    return '${(b / 1000).round()} KB';
  }
}
