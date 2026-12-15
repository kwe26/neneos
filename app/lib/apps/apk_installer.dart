import 'dart:convert';
import 'dart:io';

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../core/atl.dart';
import '../core/os.dart';
import '../wm/wm.dart';
import 'store/fdroid.dart';

/// What /opt/nene/apk-info read from an APK.
class _ApkInfo {
  _ApkInfo(Map<String, dynamic> j)
      : error = j['error'] as String?,
        file = j['file'] as String? ?? '',
        size = j['size'] as int? ?? 0,
        package = j['package'] as String? ?? '',
        label = j['label'] as String?,
        versionName = j['versionName'] as String? ?? '',
        versionCode = j['versionCode'] is int ? j['versionCode'] as int : 0,
        minSdk = j['minSdk'] is int ? j['minSdk'] as int : 0,
        permissions = (j['permissions'] as List?)?.cast<String>() ?? const [],
        abis = (j['abis'] as List?)?.cast<String>() ?? const [],
        split = j['split'] as bool? ?? false;

  final String? error, label;
  final String file, package, versionName;
  final int size, versionCode, minSdk;
  final List<String> permissions, abis;
  final bool split;

  /// Has native code, but none for x86-64 (ATL is a 64-bit PC process):
  /// its native parts can't load. Many apps only use those for one feature
  /// and start fine without them, so this warns instead of refusing.
  bool get noX64 => abis.isNotEmpty && !abis.contains('x86_64');

  /// 32-bit x86 only (no ARM to blame): "x86" in the APK, not "x86_64".
  bool get x86Only32 => noX64 && abis.contains('x86');
}

/// Opened for an .apk (Files, the browser's downloads, …): says what the
/// app is, then installs it with Android Translation Layer.
class ApkInstaller extends StatefulWidget {
  const ApkInstaller({super.key, required this.window});
  final WinEntry window;

  @override
  State<ApkInstaller> createState() => _ApkInstallerState();
}

enum _Stage { reading, ready, installing, done, failed }

class _ApkInstallerState extends State<ApkInstaller> {
  late final String path = widget.window.args?['path'] as String? ?? '';
  _ApkInfo? info;
  DroidApp? catalogue; // the same app in F-Droid's catalogue, for its name and icon
  _Stage stage = _Stage.reading;
  String? error;
  String? installedPkg;
  bool showPerms = false;

  @override
  void initState() {
    super.initState();
    final os = NeneOS.I;
    if (!AtlService.I.available && os.android.available) {
      // Waydroid image: it installs with its own notifications
      os.android.install(path);
      WidgetsBinding.instance.addPostFrameCallback((_) => _close());
      return;
    }
    _read();
  }

  Future<void> _read() async {
    try {
      final r = await Process.run('/opt/nene/apk-info', [path]);
      final i = _ApkInfo(jsonDecode((r.stdout as String).trim()) as Map<String, dynamic>);
      info = i;
      if (i.error != null) {
        error = i.error;
        stage = _Stage.failed;
      } else {
        stage = _Stage.ready;
        if (i.package.isNotEmpty) {
          FDroid.I.ensureLoaded().then((_) {
            if (mounted) setState(() => catalogue = FDroid.I.byId(i.package));
          });
        }
      }
    } catch (e) {
      error = File(path).existsSync() ? 'Couldn’t read this APK ($e).' : 'The file is gone.';
      stage = _Stage.failed;
    }
    if (mounted) setState(() {});
  }

  Future<void> _install() async {
    setState(() => stage = _Stage.installing);
    final r = await AtlService.I.installApk(path);
    if (!mounted) return;
    setState(() {
      if (r.error != null) {
        error = r.error;
        stage = _Stage.failed;
      } else {
        installedPkg = r.package;
        stage = _Stage.done;
      }
    });
  }

  void _close() => NeneOS.I.wm.close(widget.window);

  String get _name {
    final i = info;
    if (installedPkg != null) return AtlService.I.byPackage(installedPkg!)?.name ?? installedPkg!;
    return catalogue?.name ?? i?.label ?? (i?.package.isNotEmpty == true ? i!.package : path.split('/').last);
  }

  Widget _icon(double size) {
    final fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: const Color(0xFF3DDC84).withValues(alpha: 0.2), borderRadius: BorderRadius.circular(size * 0.22)),
      child: Icon(Icons.android, size: size * 0.6, color: const Color(0xFF3DDC84)),
    );
    final inst = installedPkg != null ? AtlService.I.byPackage(installedPkg!) : null;
    if (inst?.icon != null && File(inst!.icon!).existsSync()) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.18),
        child: inst.icon!.endsWith('.svg')
            ? SvgPicture.file(File(inst.icon!), width: size, height: size)
            : Image.file(File(inst.icon!), width: size, height: size, errorBuilder: (_, _, _) => fallback),
      );
    }
    final url = catalogue?.icon ?? '';
    if (url.isEmpty) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.18),
      child: Image.network(url, width: size, height: size, errorBuilder: (_, _, _) => fallback),
    );
  }

  static String _perm(String p) {
    const nice = {
      'android.permission.INTERNET': 'Full network access',
      'android.permission.ACCESS_NETWORK_STATE': 'View network connections',
      'android.permission.ACCESS_WIFI_STATE': 'View Wi-Fi connections',
      'android.permission.CAMERA': 'Take pictures and videos',
      'android.permission.RECORD_AUDIO': 'Record audio',
      'android.permission.ACCESS_FINE_LOCATION': 'Precise location',
      'android.permission.ACCESS_COARSE_LOCATION': 'Approximate location',
      'android.permission.READ_CONTACTS': 'Read your contacts',
      'android.permission.WRITE_CONTACTS': 'Modify your contacts',
      'android.permission.READ_EXTERNAL_STORAGE': 'Read your files',
      'android.permission.WRITE_EXTERNAL_STORAGE': 'Modify or delete your files',
      'android.permission.READ_MEDIA_IMAGES': 'Read your photos',
      'android.permission.POST_NOTIFICATIONS': 'Show notifications',
      'android.permission.WAKE_LOCK': 'Keep the computer awake',
      'android.permission.VIBRATE': 'Control vibration',
      'android.permission.BLUETOOTH': 'Pair with Bluetooth devices',
      'android.permission.FOREGROUND_SERVICE': 'Run in the background',
      'android.permission.RECEIVE_BOOT_COMPLETED': 'Run at startup',
      'android.permission.READ_PHONE_STATE': 'Read phone status and identity',
      'android.permission.CALL_PHONE': 'Make phone calls',
      'android.permission.SEND_SMS': 'Send text messages',
    };
    return nice[p] ?? p.split('.').last.replaceAll('_', ' ').toLowerCase();
  }

  String _size(int b) => b >= 1 << 20 ? '${(b / (1 << 20)).toStringAsFixed(1)} MB' : '${(b / 1024).round()} KB';

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    final i = info;
    final already = i != null && i.package.isNotEmpty ? AtlService.I.byPackage(i.package) : null;

    Widget body;
    switch (stage) {
      case _Stage.reading:
        body = const Center(child: CircularProgressIndicator());
      case _Stage.ready || _Stage.installing:
        body = ListView(padding: const EdgeInsets.fromLTRB(24, 20, 24, 12), children: [
          Row(children: [
            _icon(64),
            const SizedBox(width: 16),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(_name, style: theme.textTheme.titleLarge, maxLines: 2, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 2),
                Text(
                  [if (i!.package.isNotEmpty) i.package, if (i.versionName.isNotEmpty) 'version ${i.versionName}', _size(i.size)].join('  ·  '),
                  style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                ),
                if (catalogue != null) ...[
                  const SizedBox(height: 4),
                  Row(children: [
                    Icon(Icons.verified_outlined, size: 14, color: scheme.primary),
                    const SizedBox(width: 4),
                    Text('Also in F-Droid', style: TextStyle(fontSize: 12, color: scheme.primary)),
                  ]),
                ],
              ]),
            ),
          ]),
          if (catalogue != null && catalogue!.summary.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(catalogue!.summary),
          ],
          const SizedBox(height: 14),
          if (i.noX64)
            _note(
                scheme,
                Icons.warning_amber_rounded,
                true,
                i.x86Only32
                    ? 'This app’s native code is 32-bit x86 (${i.abis.join(', ')}). NeneOS runs 64-bit (x86-64) Android code, '
                        'so the parts that need it won’t load. Many apps still start; try it.'
                    : 'This app’s native code is for phones (${i.abis.join(', ')}), not x86-64. The parts that need it won’t '
                        'load; it may still start if it uses them only for some features.')
          else if (i.split)
            _note(scheme, Icons.warning_amber_rounded, true,
                'This looks like part of a split app (no code in this file). Install the full APK instead.')
          else if (already != null)
            _note(scheme, Icons.info_outline, false, '${already.name} is already installed. Installing replaces it; its data is kept.'),
          _note(scheme, Icons.android, false,
              'Android apps run with Android Translation Layer, in their own window. Not every app works yet; '
              'apps that need Google Play services won’t.'),
          if (i.permissions.isNotEmpty) ...[
            const SizedBox(height: 4),
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => setState(() => showPerms = !showPerms),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(children: [
                  Icon(Icons.shield_outlined, size: 18, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 10),
                  Expanded(child: Text('Asks for ${i.permissions.length} permission${i.permissions.length == 1 ? '' : 's'}')),
                  Icon(showPerms ? Icons.expand_less : Icons.expand_more, size: 20),
                ]),
              ),
            ),
            if (showPerms)
              for (final p in i.permissions.toSet())
                Padding(
                  padding: const EdgeInsets.only(left: 28, bottom: 4),
                  child: Text('• ${_perm(p)}', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                ),
          ],
          if (stage == _Stage.installing) ...[
            const SizedBox(height: 14),
            const LinearProgressIndicator(),
            const SizedBox(height: 6),
            Text('Installing…', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          ],
        ]);
      case _Stage.done:
        body = Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            _icon(80),
            const SizedBox(height: 14),
            Text(_name, style: theme.textTheme.titleLarge),
            const SizedBox(height: 6),
            Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.check_circle, size: 18, color: scheme.primary),
              const SizedBox(width: 6),
              const Text('Installed. You’ll find it in Start.'),
            ]),
          ]),
        );
      case _Stage.failed:
        body = Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.error_outline, size: 52, color: scheme.error),
              const SizedBox(height: 12),
              Text('Couldn’t install ${info?.error == null ? _name : path.split('/').last}', style: theme.textTheme.titleMedium),
              const SizedBox(height: 6),
              Text(error ?? '', textAlign: TextAlign.center, style: TextStyle(color: scheme.onSurfaceVariant)),
            ]),
          ),
        );
    }

    final canInstall = stage == _Stage.ready && i != null && AtlService.I.available;
    return Column(children: [
      Expanded(child: body),
      Container(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
        decoration: BoxDecoration(border: Border(top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)))),
        child: Row(children: [
          if (!AtlService.I.available && stage == _Stage.ready)
            Expanded(child: Text('Android support isn’t included in this image.', style: TextStyle(color: scheme.error, fontSize: 12)))
          else
            const Spacer(),
          if (stage == _Stage.done) ...[
            TextButton(onPressed: _close, child: const Text('Done')),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: () {
                final a = AtlService.I.byPackage(installedPkg!);
                if (a != null) AtlService.I.launch(a);
                _close();
              },
              child: const Text('Open'),
            ),
          ] else if (stage == _Stage.failed)
            FilledButton.tonal(onPressed: _close, child: const Text('Close'))
          else ...[
            TextButton(onPressed: stage == _Stage.installing ? null : _close, child: const Text('Cancel')),
            const SizedBox(width: 8),
            FilledButton(onPressed: canInstall ? _install : null, child: Text(already != null ? 'Reinstall' : (i?.noX64 ?? false) ? 'Install anyway' : 'Install')),
          ],
        ]),
      ),
    ]);
  }

  Widget _note(ColorScheme scheme, IconData icon, bool warn, String text) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: warn ? scheme.errorContainer.withValues(alpha: 0.45) : scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 18, color: warn ? scheme.onErrorContainer : scheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: Text(text, style: TextStyle(fontSize: 12, color: warn ? scheme.onErrorContainer : scheme.onSurfaceVariant)),
          ),
        ]),
      );
}
