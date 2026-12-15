import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../core/installer.dart';
import '../../core/os.dart';
import '../../wm/wm.dart';
import 'partition_editor.dart';

const _pink = Color(0xFFFF8FB1);

enum _Layout { erase, free, partition, custom }

enum _Step { welcome, disk, layout, options, review, running, done }

/// NeneOS installer, recovery and updates, depending on how NeneOS started:
/// live session: install to a disk, or update an existing installation;
/// recovery: restore the installed system from its recovery image;
/// installed: update from an ISO file, or restart into recovery.
class InstallerApp extends StatefulWidget {
  const InstallerApp({super.key, required this.window});
  final WinEntry window;

  @override
  State<InstallerApp> createState() => _InstallerAppState();
}

class _InstallerAppState extends State<InstallerApp> {
  ProbeResult? probe;
  String? probeError;
  _Step step = _Step.welcome;
  Disk? disk;
  _Layout layout = _Layout.erase;
  DiskPart? part;
  PartitionPlan? plan; // advanced partitioning
  bool recovery = true;
  int swapMb = 0;
  InstallJob? job;
  String jobKind = 'install'; // install | update | restore | stage
  final _isoCtl = TextEditingController();
  bool showLog = false;

  @override
  void initState() {
    super.initState();
    final iso = (widget.window.args?['iso'] ?? widget.window.args?['path']) as String?;
    if (iso != null) _isoCtl.text = iso;
    _probe();
  }

  @override
  void dispose() {
    _isoCtl.dispose();
    super.dispose();
  }

  Future<void> _probe() async {
    setState(() {
      probe = null;
      probeError = null;
    });
    try {
      final p = await InstallerService.probe();
      if (!mounted) return;
      setState(() {
        probe = p;
        if (p.mode == BootMode.installed && _isoCtl.text.isEmpty) _isoCtl.text = _findIso() ?? '';
      });
    } catch (e) {
      if (mounted) setState(() => probeError = '$e');
    }
  }

  String? _findIso() {
    final dl = Directory('${NeneOS.I.userHome}/Downloads');
    if (!dl.existsSync()) return null;
    final isos = dl.listSync().whereType<File>().where((f) => f.path.toLowerCase().endsWith('.iso')).toList()
      ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    return isos.firstOrNull?.path;
  }

  void _start(String kind, String title, List<String> args) {
    final j = InstallerService.run(title, args);
    j.addListener(() {
      if (mounted) setState(() {});
      if (j.done && mounted) setState(() => step = _Step.done);
    });
    setState(() {
      job = j;
      jobKind = kind;
      step = _Step.running;
      showLog = false;
    });
  }

  // ---------------------------------------------------------------- sizes

  int get _needRoot => (probe?.neededRoot ?? 0) + swapMb * 1048576;
  int get _needRec => recovery ? (probe?.recoverySize ?? 0) : 0;
  int get _needEfi => (probe?.efi ?? false) ? 512 * 1048576 : 1048576;

  /// Advanced: the NeneOS partition holds the system and the recovery image.
  int get _needCustomRoot => _needRoot + (recovery ? (probe?.imageSize ?? 0) : 0);

  bool get _customOk => plan != null && plan!.problems(efi: probe!.efi, needRoot: _needCustomRoot).isEmpty;

  void _advanced() => setState(() {
        plan ??= PartitionPlan(probe!);
        layout = _Layout.custom;
        step = _Step.layout;
      });

  bool _diskOk(Disk d) => !d.bootMedium && !d.readonly && d.size >= _needRoot + _needRec + 600 * 1048576;

  bool get _freeOk =>
      disk != null && disk!.pttype == 'gpt' && disk!.largestFree >= _needRoot + _needRec + (_espOnDisk ? 0 : _needEfi);

  bool get _espOnDisk => disk?.parts.any((p) => p.isEsp) ?? false;

  List<DiskPart> get _replaceable => disk == null
      ? const []
      : disk!.parts.where((p) => !p.isEsp && !p.isBiosBoot && p.size >= _needRoot + (recovery ? (probe?.imageSize ?? 0) : 0)).toList();

  // ---------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (!InstallerService.available) {
      return const Center(child: Text('The installer isn’t part of this image.'));
    }
    if (probeError != null) {
      return _center(Icons.error_outline, 'The installer couldn’t start', probeError!,
          action: FilledButton.tonal(onPressed: _probe, child: const Text('Try again')));
    }
    final p = probe;
    if (p == null) return const Center(child: CircularProgressIndicator());
    if (step == _Step.running || step == _Step.done) return _runningView(scheme);
    return switch (p.mode) {
      BootMode.installed => _installedView(scheme, p),
      BootMode.recovery => _recoveryView(scheme, p),
      BootMode.update => _updateFailedView(scheme, p),
      BootMode.live => _wizard(scheme, p),
    };
  }

  Widget _center(IconData icon, String title, String body, {Widget? action}) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 52, color: scheme.onSurfaceVariant),
          const SizedBox(height: 12),
          Text(title, style: Theme.of(context).textTheme.titleLarge, textAlign: TextAlign.center),
          const SizedBox(height: 6),
          Text(body, textAlign: TextAlign.center, style: TextStyle(color: scheme.onSurfaceVariant)),
          if (action != null) ...[const SizedBox(height: 16), action],
        ]),
      ),
    );
  }

  Widget _logo(double size) => ClipOval(
        child: Image.file(File('/usr/share/pixmaps/neneos.png'),
            width: size,
            height: size,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => Icon(Icons.download_for_offline, size: size, color: _pink)),
      );

  // ---------------------------------------------------------------- live: wizard

  static const _steps = [
    (_Step.welcome, 'Welcome'),
    (_Step.disk, 'Disk'),
    (_Step.layout, 'Partitions'),
    (_Step.options, 'Options'),
    (_Step.review, 'Review'),
  ];

  Widget _wizard(ColorScheme scheme, ProbeResult p) {
    final idx = _steps.indexWhere((s) => s.$1 == step);
    return Row(children: [
      Container(
        width: 200,
        color: scheme.surfaceContainerLow,
        padding: const EdgeInsets.fromLTRB(16, 22, 12, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            _logo(34),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('NeneOS', style: Theme.of(context).textTheme.titleMedium),
                Text('Installer · ${p.version}', style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
              ]),
            ),
          ]),
          const SizedBox(height: 26),
          for (final (i, s) in _steps.indexed)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(children: [
                Container(
                  width: 24,
                  height: 24,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: i < idx ? _pink : (i == idx ? _pink.withValues(alpha: 0.25) : Colors.transparent),
                    border: Border.all(color: i <= idx ? _pink : scheme.outlineVariant, width: 1.5),
                  ),
                  child: i < idx
                      ? const Icon(Icons.check, size: 14, color: Colors.black)
                      : Text('${i + 1}', style: TextStyle(fontSize: 11, color: i == idx ? _pink : scheme.onSurfaceVariant)),
                ),
                const SizedBox(width: 10),
                Text(s.$2,
                    style: TextStyle(
                        fontWeight: i == idx ? FontWeight.w600 : null, color: i <= idx ? scheme.onSurface : scheme.onSurfaceVariant)),
              ]),
            ),
          const Spacer(),
          Text(p.efi ? 'Firmware: UEFI' : 'Firmware: BIOS (legacy)', style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
        ]),
      ),
      Expanded(
        child: Column(children: [
          Expanded(
            child: switch (step) {
              _Step.welcome => _welcome(scheme, p),
              _Step.disk => _diskStep(scheme, p),
              _Step.layout => _layoutStep(scheme, p),
              _Step.options => _optionsStep(scheme, p),
              _ => _reviewStep(scheme, p),
            },
          ),
          if (step != _Step.welcome) _navBar(scheme),
        ]),
      ),
    ]);
  }

  Widget _page(String title, String subtitle, List<Widget> children) => ListView(
        padding: const EdgeInsets.fromLTRB(28, 24, 28, 16),
        children: [
          Text(title, style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 4),
          Text(subtitle, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          const SizedBox(height: 18),
          ...children,
        ],
      );

  Widget _bigChoice({
    required IconData icon,
    required String title,
    required String body,
    required VoidCallback? onTap,
    bool selected = false,
    Widget? extra,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Opacity(
        opacity: onTap == null ? 0.5 : 1,
        child: Material(
          color: selected ? _pink.withValues(alpha: 0.13) : scheme.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: selected ? _pink : scheme.outlineVariant.withValues(alpha: 0.5), width: selected ? 1.5 : 1),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(icon, size: 28, color: selected ? _pink : scheme.onSurfaceVariant),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 3),
                    Text(body, style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
                    ?extra,
                  ]),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _welcome(ColorScheme scheme, ProbeResult p) {
    return ListView(padding: const EdgeInsets.fromLTRB(28, 28, 28, 20), children: [
      Row(children: [
        _logo(72),
        const SizedBox(width: 18),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Welcome to NeneOS ${p.version}', style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 4),
            Text('You’re running NeneOS from the USB stick or DVD. Install it to keep your apps and files, '
                'or keep trying it; nothing on this PC changes until you confirm.',
                style: TextStyle(color: scheme.onSurfaceVariant)),
          ]),
        ),
      ]),
      const SizedBox(height: 24),
      if (p.imageError != null)
        _warn(scheme, p.imageError!)
      else ...[
        _bigChoice(
          icon: Icons.download_for_offline_outlined,
          title: 'Install NeneOS',
          body: 'Put NeneOS on this PC’s disk, next to another system or on its own. '
              'Needs about ${InstallerService.size(p.neededRoot + p.recoverySize)} with the recovery image.',
          onTap: () => setState(() => step = _Step.disk),
        ),
        for (final i in p.installs)
          _bigChoice(
            icon: Icons.system_update_alt,
            title: 'Update NeneOS on ${i.disk.split('/').last}',
            body: 'Installed: ${i.version}${i.build.isNotEmpty ? ' (${i.build})' : ''}  →  this USB: ${p.version}'
                '${p.build.isNotEmpty ? ' (${p.build})' : ''}. Your accounts, files, apps and settings are kept.',
            onTap: () => _confirmUpdate(i, p),
          ),
      ],
      _bigChoice(
        icon: Icons.play_circle_outline,
        title: 'Keep trying NeneOS',
        body: 'Use it from the USB stick. Changes are gone after a restart.',
        onTap: () => NeneOS.I.wm.close(widget.window),
      ),
    ]);
  }

  Widget _warn(ColorScheme scheme, String text, {bool error = true}) => Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: error ? scheme.errorContainer.withValues(alpha: 0.5) : scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(error ? Icons.warning_amber_rounded : Icons.info_outline,
              size: 20, color: error ? scheme.onErrorContainer : scheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: TextStyle(color: error ? scheme.onErrorContainer : scheme.onSurfaceVariant))),
        ]),
      );

  Widget _diskStep(ColorScheme scheme, ProbeResult p) {
    final disks = p.disks;
    return _page('Where should NeneOS go?', 'Choose a disk. The next step decides what happens to what’s on it.', [
      if (disks.isEmpty) _warn(scheme, 'No disks were found.'),
      for (final d in disks)
        Builder(builder: (context) {
          final ok = _diskOk(d);
          final why = d.bootMedium
              ? 'NeneOS is running from this disk'
              : d.readonly
                  ? 'Read-only'
                  : !ok
                      ? 'Too small (needs ${InstallerService.size(_needRoot + _needRec + 600 * 1048576)})'
                      : null;
          return _bigChoice(
            icon: d.icon,
            title: '${d.title}  ·  ${InstallerService.size(d.size)}',
            body: [
              d.path,
              if (d.tran.isNotEmpty) d.tran.toUpperCase(),
              d.pttype.isEmpty ? 'empty' : (d.pttype == 'gpt' ? 'GPT' : 'MBR'),
              if (d.parts.isNotEmpty) '${d.parts.length} partition${d.parts.length == 1 ? '' : 's'}',
              if (d.hasWindows) 'Windows found',
              ?why,
            ].join('  ·  '),
            selected: disk?.path == d.path,
            onTap: ok
                ? () => setState(() {
                      disk = d;
                      part = null;
                      layout = _freeOk ? _Layout.free : _Layout.erase;
                    })
                : null,
            extra: Padding(padding: const EdgeInsets.only(top: 10), child: _PartitionBar(disk: d)),
          );
        }),
      Wrap(spacing: 8, children: [
        TextButton.icon(onPressed: _probe, icon: const Icon(Icons.refresh, size: 18), label: const Text('Look for disks again')),
        TextButton.icon(
          onPressed: disks.any((d) => !d.bootMedium && !d.readonly) ? _advanced : null,
          icon: const Icon(Icons.tune, size: 18),
          label: const Text('Advanced partitioning…'),
        ),
      ]),
    ]);
  }

  Widget _advancedChoice(ColorScheme scheme, ProbeResult p) => _bigChoice(
        icon: Icons.tune,
        title: 'Advanced: manage partitions yourself',
        body: 'Create, delete and format partitions on any disk, and choose the partition for NeneOS'
            '${p.efi ? ', the EFI system partition for the boot loader' : ''} and swap. Nothing changes until you press Install.',
        selected: layout == _Layout.custom,
        onTap: () => setState(() {
          plan ??= PartitionPlan(p);
          layout = _Layout.custom;
        }),
        extra: layout == _Layout.custom
            ? Padding(
                padding: const EdgeInsets.only(top: 12),
                child: PartitionEditor(
                  plan: plan!,
                  probe: p,
                  needRoot: _needCustomRoot,
                  initialDisk: disk?.path,
                  onChanged: () => setState(() {}),
                ),
              )
            : null,
      );

  Widget _layoutStep(ColorScheme scheme, ProbeResult p) {
    if (disk == null) {
      return _page('Advanced partitioning', 'Choose where NeneOS goes. Nothing changes until you press Install.', [
        _advancedChoice(scheme, p),
      ]);
    }
    final d = disk!;
    final free = d.largestFree;
    final freeWhy = d.pttype != 'gpt'
        ? (d.pttype.isEmpty ? 'The disk is empty: erase it instead.' : 'Needs a GPT disk; this one uses MBR.')
        : free < _needRoot + _needRec
            ? 'Largest free area is ${InstallerService.size(free)}; NeneOS needs ${InstallerService.size(_needRoot + _needRec + (_espOnDisk ? 0 : _needEfi))}.'
            : null;
    return _page('Partitions on ${d.name}', '${d.title} · ${InstallerService.size(d.size)}', [
      _PartitionBar(disk: d, selected: layout == _Layout.partition ? part?.path : null, height: 34, labels: true),
      const SizedBox(height: 18),
      _bigChoice(
        icon: Icons.layers_clear_outlined,
        title: 'Erase disk and install NeneOS',
        body: 'Everything on ${d.name} is deleted. NeneOS creates its own partitions: EFI system and BIOS boot '
            '(so it starts on UEFI and older BIOS PCs)${recovery ? ', a recovery partition' : ''} and the system.',
        selected: layout == _Layout.erase,
        onTap: () => setState(() => layout = _Layout.erase),
        extra: d.hasWindows && layout == _Layout.erase
            ? Padding(padding: const EdgeInsets.only(top: 8), child: _warn(scheme, 'Windows on this disk will be deleted.'))
            : null,
      ),
      _bigChoice(
        icon: Icons.view_week_outlined,
        title: 'Install alongside${d.hasWindows ? ' Windows' : ''} (use free space)',
        body: freeWhy ??
            'Uses the ${InstallerService.size(free)} of unpartitioned space; existing partitions aren’t touched. '
                'The boot menu lets you choose${d.hasWindows ? ' Windows or NeneOS' : ' a system'} at start.',
        selected: layout == _Layout.free,
        onTap: freeWhy == null ? () => setState(() => layout = _Layout.free) : null,
        extra: freeWhy != null && d.pttype == 'gpt'
            ? Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('Tip: shrink a partition in its own system (e.g. Windows Disk Management) to make free space.',
                    style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              )
            : null,
      ),
      _bigChoice(
        icon: Icons.swap_horiz,
        title: 'Replace a partition',
        body: 'Format one partition and put NeneOS on it (the recovery image is kept inside it). Other partitions stay.',
        selected: layout == _Layout.partition,
        onTap: _replaceable.isEmpty ? null : () => setState(() => layout = _Layout.partition),
        extra: layout == _Layout.partition
            ? Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Column(children: [
                  for (final pt in d.parts.where((x) => !x.isEsp && !x.isBiosBoot))
                    RadioListTile<String>(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: pt.path,
                      groupValue: part?.path,
                      onChanged: _replaceable.contains(pt) ? (_) => setState(() => part = pt) : null,
                      title: Text('${pt.name}  ·  ${pt.describe}'),
                      subtitle: Text(_replaceable.contains(pt)
                          ? InstallerService.size(pt.size)
                          : '${InstallerService.size(pt.size)} — too small'),
                    ),
                ]),
              )
            : null,
      ),
      _advancedChoice(scheme, p),
    ]);
  }

  Widget _optionsStep(ColorScheme scheme, ProbeResult p) {
    return _page('Options', 'You can change these later only by reinstalling.', [
      Material(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        child: Column(children: [
          SwitchListTile(
            secondary: const Icon(Icons.restore),
            title: const Text('Keep a recovery image'),
            subtitle: Text('A copy of this NeneOS (${InstallerService.size(p.imageSize)}) for “NeneOS Recovery” in the boot menu: '
                'repair or restore the system to how it was installed, even if it doesn’t start. Also used for updates.'),
            value: recovery,
            onChanged: (v) => setState(() => recovery = v),
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.memory),
            title: const Text('Swap file'),
            subtitle: const Text('Extra memory on disk, for PCs with little RAM.'),
            trailing: DropdownButton<int>(
              value: swapMb,
              underline: const SizedBox(),
              items: const [
                DropdownMenuItem(value: 0, child: Text('None')),
                DropdownMenuItem(value: 2048, child: Text('2 GB')),
                DropdownMenuItem(value: 4096, child: Text('4 GB')),
                DropdownMenuItem(value: 8192, child: Text('8 GB')),
              ],
              onChanged: (v) => setState(() => swapMb = v ?? 0),
            ),
          ),
        ]),
      ),
      const SizedBox(height: 14),
      _warn(
          scheme,
          p.efi
              ? 'This PC starts in UEFI mode. If Secure Boot is on, turn it off in the firmware settings: NeneOS’s boot loader isn’t signed.'
              : 'This PC starts in BIOS (legacy) mode.',
          error: false),
    ]);
  }

  List<(IconData, String)> get _plan {
    final p = probe!;
    final out = <(IconData, String)>[];
    if (layout == _Layout.custom) {
      for (final (icon, text, _) in plan!.describe()) {
        out.add((icon, text));
      }
      out.add((Icons.content_copy, 'Copy NeneOS ${p.version}'));
      if (recovery) out.add((Icons.restore, 'Save the recovery image inside the NeneOS partition'));
      if (swapMb > 0 && plan!.swap == null) out.add((Icons.memory, 'Create a ${swapMb ~/ 1024} GB swap file'));
      out.add((Icons.rocket_launch_outlined, 'Install the boot loader (${p.efi ? 'UEFI' : 'BIOS'})'));
      return out;
    }
    final d = disk!;
    switch (layout) {
      case _Layout.erase:
        out.add((Icons.delete_forever_outlined, 'Erase all of ${d.name} (${d.title}, ${InstallerService.size(d.size)})'));
        out.add((Icons.add_box_outlined, 'Create: BIOS boot 1 MB · EFI system 512 MB'
            '${recovery ? ' · Recovery ${InstallerService.size(p.recoverySize)}' : ''} · NeneOS (the rest)'));
      case _Layout.free:
        out.add((Icons.add_box_outlined, 'In ${InstallerService.size(d.largestFree)} of free space on ${d.name}: '
            '${!_espOnDisk && p.efi ? 'EFI system 512 MB · ' : ''}${!p.efi ? 'BIOS boot 1 MB · ' : ''}'
            '${recovery ? 'Recovery ${InstallerService.size(p.recoverySize)} · ' : ''}NeneOS (the rest)'));
        if (_espOnDisk && p.efi) out.add((Icons.link, 'Use the existing EFI system partition (nothing is deleted from it)'));
      case _Layout.partition:
        out.add((Icons.delete_forever_outlined, 'Format ${part!.name} (${part!.describe}, ${InstallerService.size(part!.size)})'));
      case _Layout.custom:
        break;
    }
    out.add((Icons.content_copy, 'Copy NeneOS ${p.version}'));
    if (recovery) out.add((Icons.restore, 'Save the recovery image and add “NeneOS Recovery” to the boot menu'));
    if (swapMb > 0) out.add((Icons.memory, 'Create a ${swapMb ~/ 1024} GB swap file'));
    out.add((Icons.rocket_launch_outlined, 'Install the boot loader (${p.efi ? 'UEFI' : 'BIOS'}${layout == _Layout.erase ? ' + ${p.efi ? 'BIOS' : 'UEFI'} fallback' : ''})'));
    return out;
  }

  Widget _reviewStep(ColorScheme scheme, ProbeResult p) {
    return _page('Ready to install', 'Check what will happen. The disk changes once you press Install.', [
      Material(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(children: [
            for (final (icon, text) in _plan)
              ListTile(
                dense: true,
                leading: Icon(icon, size: 20, color: icon == Icons.delete_forever_outlined ? scheme.error : scheme.onSurfaceVariant),
                title: Text(text, style: const TextStyle(fontSize: 13.5)),
              ),
          ]),
        ),
      ),
      const SizedBox(height: 14),
      if (layout != _Layout.free) _warn(scheme, 'Back up anything you need first: the erased data can’t be recovered.'),
    ]);
  }

  bool get _canNext => switch (step) {
        _Step.disk => disk != null,
        _Step.layout => switch (layout) {
            _Layout.erase => true,
            _Layout.free => _freeOk,
            _Layout.partition => part != null,
            _Layout.custom => _customOk,
          },
        _ => true,
      };

  Widget _navBar(ColorScheme scheme) {
    final idx = _steps.indexWhere((s) => s.$1 == step);
    final last = step == _Step.review;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 14),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)))),
      child: Row(children: [
        TextButton(onPressed: () => setState(() => step = _steps[idx - 1].$1), child: const Text('Back')),
        const Spacer(),
        if (last)
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: layout == _Layout.free ? null : scheme.error,
                foregroundColor: layout == _Layout.free ? null : scheme.onError),
            onPressed: _install,
            icon: const Icon(Icons.download_for_offline),
            label: const Text('Install'),
          )
        else
          FilledButton(onPressed: _canNext ? () => setState(() => step = _steps[idx + 1].$1) : null, child: const Text('Next')),
      ]),
    );
  }

  Future<void> _install() async {
    if (layout == _Layout.custom) {
      final destructive = plan!.describe().where((x) => x.$3).map((x) => x.$2).toList();
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          icon: Icon(Icons.warning_amber_rounded, color: Theme.of(c).colorScheme.error),
          title: const Text('Change partitions and install?'),
          content: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (destructive.isEmpty)
                const Text('Only free space and new partitions are used; no existing data is erased.')
              else ...[
                const Text('These erase data for good:'),
                const SizedBox(height: 8),
                for (final t in destructive) Text('•  $t'),
              ],
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error),
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Change and install'),
            ),
          ],
        ),
      );
      if (ok != true) return;
      _start('install', 'Installing NeneOS', [
        'install',
        '--layout', 'custom',
        '--plan', plan!.toJson(),
        if (!recovery) '--no-recovery',
        if (swapMb > 0 && plan!.swap == null) ...['--swap', '$swapMb'],
      ]);
      return;
    }
    final d = disk!;
    if (layout != _Layout.free) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          icon: Icon(Icons.warning_amber_rounded, color: Theme.of(c).colorScheme.error),
          title: Text(layout == _Layout.erase ? 'Erase ${d.name}?' : 'Format ${part!.name}?'),
          content: Text(layout == _Layout.erase
              ? 'Everything on ${d.title} (${InstallerService.size(d.size)}) will be deleted for good.'
              : 'Everything on ${part!.name} (${part!.describe}) will be deleted for good.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error),
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Erase and install'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    _start('install', 'Installing NeneOS', [
      'install',
      '--disk', d.path,
      '--layout', layout.name,
      if (layout == _Layout.partition) ...['--part', part!.path],
      if (!recovery) '--no-recovery',
      if (swapMb > 0) ...['--swap', '$swapMb'],
    ]);
  }

  Future<void> _confirmUpdate(NeneInstall i, ProbeResult p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.system_update_alt),
        title: Text('Update NeneOS to ${p.version}?'),
        content: Text('The system on ${i.root} is replaced with this version. Accounts, files, Wi-Fi networks, '
            'installed apps and settings are kept${i.hasRecovery ? ', and the recovery image is updated too' : ''}.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Update')),
        ],
      ),
    );
    if (ok == true) _start('update', 'Updating NeneOS', ['update', '--root', i.root]);
  }

  // ---------------------------------------------------------------- progress / done

  Widget _runningView(ColorScheme scheme) {
    final j = job!;
    final failed = j.done && j.error != null;
    final ok = j.ok;
    final (doneTitle, doneBody) = switch (jobKind) {
      'install' => ('NeneOS is installed', 'Remove the USB stick or DVD, then restart to start NeneOS from the disk.'),
      'update' => ('NeneOS is updated', 'Restart to use the new version.'),
      'restore' => ('NeneOS is restored', 'Restart to start the restored system.'),
      _ => ('The update is ready', 'Restart now: NeneOS installs the update while starting, then restarts once more.'),
    };
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (ok)
              const Icon(Icons.check_circle, size: 64, color: _pink)
            else if (failed)
              Icon(Icons.error_outline, size: 64, color: scheme.error)
            else
              _logo(72),
            const SizedBox(height: 16),
            Text(ok ? doneTitle : (failed ? '${j.title} failed' : j.title), style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 8),
            Text(
              ok ? doneBody : (failed ? j.error! : j.status),
              textAlign: TextAlign.center,
              style: TextStyle(color: failed ? scheme.error : scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 18),
            if (!j.done) ...[
              LinearProgressIndicator(value: j.progress > 0 ? j.progress : null, minHeight: 8, borderRadius: BorderRadius.circular(4)),
              const SizedBox(height: 6),
              Text('${(j.progress * 100).round()}%', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              const SizedBox(height: 6),
              Text('Don’t turn off the PC.', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
            ],
            if (ok)
              Row(mainAxisSize: MainAxisSize.min, children: [
                if (jobKind != 'stage')
                  TextButton(onPressed: () => NeneOS.I.power('poweroff'), child: const Text('Shut down')),
                const SizedBox(width: 8),
                FilledButton.icon(
                    onPressed: () => NeneOS.I.power('reboot'), icon: const Icon(Icons.restart_alt), label: const Text('Restart now')),
              ]),
            if (failed)
              Row(mainAxisSize: MainAxisSize.min, children: [
                TextButton(onPressed: () => setState(() => showLog = !showLog), child: Text(showLog ? 'Hide details' : 'Details')),
                const SizedBox(width: 8),
                FilledButton.tonal(
                  onPressed: () {
                    setState(() {
                      job = null;
                      step = _Step.welcome;
                    });
                    _probe();
                  },
                  child: const Text('Back'),
                ),
              ]),
            if (showLog)
              Container(
                margin: const EdgeInsets.only(top: 12),
                height: 160,
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(color: scheme.surfaceContainerLowest, borderRadius: BorderRadius.circular(8)),
                child: SingleChildScrollView(
                  reverse: true,
                  child: SelectableText(
                    '${j.log.join('\n')}\n\nFull log: /var/log/nene-installer.log',
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                  ),
                ),
              ),
          ]),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- recovery

  NeneInstall? get _target {
    final p = probe!;
    final want = InstallerService.targetUuid;
    return p.installs.where((i) => i.rootUuid == want).firstOrNull ?? p.installs.firstOrNull;
  }

  Widget _recoveryView(ColorScheme scheme, ProbeResult p) {
    final t = _target;
    return ListView(padding: const EdgeInsets.fromLTRB(32, 30, 32, 24), children: [
      Row(children: [
        const Icon(Icons.healing, size: 56, color: _pink),
        const SizedBox(width: 18),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('NeneOS Recovery', style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 4),
            Text(
                t == null
                    ? 'No installed NeneOS was found on this PC.'
                    : 'Installed NeneOS ${t.version} on ${t.root}. The recovery image is NeneOS ${p.version}'
                        '${p.build.isNotEmpty ? ' (${p.build})' : ''}.',
                style: TextStyle(color: scheme.onSurfaceVariant)),
          ]),
        ),
      ]),
      const SizedBox(height: 24),
      if (t != null) ...[
        _bigChoice(
          icon: Icons.settings_backup_restore,
          title: 'Restore NeneOS and keep my files',
          body: 'The system is put back to the recovery image: system files, settings of the system itself and the boot loader '
              'are repaired. Accounts, files and apps in people’s folders are kept.',
          onTap: () => _confirmRestore(t, 'keep'),
        ),
        _bigChoice(
          icon: Icons.delete_sweep_outlined,
          title: 'Erase everything and restore',
          body: 'Like a new installation: all accounts, files and apps are deleted, and NeneOS is as it was installed.',
          onTap: () => _confirmRestore(t, 'erase'),
        ),
        if (t.backups.isNotEmpty)
          _bigChoice(
            icon: Icons.history,
            title: 'Restore a system backup',
            body: 'Undo changes made in Advanced Terminal: the system goes back to a backup taken before a session '
                '(${t.backups.length} available). People’s files are kept.',
            onTap: () => _pickBackup(t),
          ),
      ],
      _bigChoice(
        icon: Icons.terminal,
        title: 'Open a terminal',
        body: 'For manual repairs. Your installed system can be mounted from Files.',
        onTap: () => NeneOS.I.openApp('terminal'),
      ),
      _bigChoice(
        icon: Icons.restart_alt,
        title: 'Restart without changes',
        body: 'Start the installed NeneOS normally.',
        onTap: () => NeneOS.I.power('reboot'),
      ),
    ]);
  }

  Future<void> _pickBackup(NeneInstall t) async {
    final name = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.history),
        title: const Text('Restore a system backup'),
        content: SizedBox(
          width: 460,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('The system files go back to how they were when the backup was taken. '
                'People’s files, Dev Containers and logs are kept.'),
            const SizedBox(height: 12),
            for (final b in t.backups)
              ListTile(
                leading: const Icon(Icons.inventory_2_outlined),
                title: Text('${b['time'] ?? b['name']}'),
                subtitle: Text('Before an Advanced Terminal session by ${b['user'] ?? '?'} · '
                    'NeneOS ${b['version'] ?? ''} · ${InstallerService.size((b['size'] as num?)?.toInt() ?? 0)}'),
                onTap: () => Navigator.pop(c, b['name'] as String),
              ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel'))],
      ),
    );
    if (name != null) _start('restore', 'Restoring the backup', ['restore-backup', '--root', t.root, '--backup', name]);
  }

  Future<void> _confirmRestore(NeneInstall t, String mode) async {
    final erase = mode == 'erase';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        icon: Icon(erase ? Icons.delete_sweep_outlined : Icons.settings_backup_restore,
            color: erase ? Theme.of(c).colorScheme.error : null),
        title: Text(erase ? 'Erase everything and restore?' : 'Restore NeneOS?'),
        content: Text(erase
            ? 'All accounts, files and apps on this NeneOS are deleted for good.'
            : 'The system files go back to NeneOS ${probe!.version}. People’s files are kept.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(
            style: erase ? FilledButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error) : null,
            onPressed: () => Navigator.pop(c, true),
            child: Text(erase ? 'Erase and restore' : 'Restore'),
          ),
        ],
      ),
    );
    if (ok == true) _start('restore', 'Restoring NeneOS', ['restore', '--root', t.root, '--mode', mode]);
  }

  // ---------------------------------------------------------------- update boot that failed

  Widget _updateFailedView(ColorScheme scheme, ProbeResult p) {
    final err = InstallerService.updateFailure;
    return _center(
      err == null ? Icons.system_update_alt : Icons.error_outline,
      err == null ? 'Updating NeneOS…' : 'The update didn’t finish',
      err == null
          ? 'This start applies an update; it restarts when it’s done.'
          : '$err\n\nRestart to try again with the old system, or choose “NeneOS Recovery” in the boot menu to restore it. '
              'Details: /var/log/nene-installer.log',
      action: FilledButton.icon(onPressed: () => NeneOS.I.power('reboot'), icon: const Icon(Icons.restart_alt), label: const Text('Restart')),
    );
  }

  // ---------------------------------------------------------------- installed: updates + recovery

  Widget _installedView(ColorScheme scheme, ProbeResult p) {
    final inst = p.install;
    final hasRec = inst?['recovery'] != null;
    final staged = p.staged;
    return _page('Updates & recovery', 'NeneOS ${p.version}${p.build.isNotEmpty ? ' (build ${p.build})' : ''}', [
      if (inst == null)
        _warn(scheme, 'This NeneOS wasn’t installed with the NeneOS installer, so updates and recovery aren’t set up.'),
      if (staged != null)
        _warn(scheme, 'NeneOS ${staged['version']} is ready to install. Restart to update.', error: false),
      Material(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Row(children: [
              Icon(Icons.system_update_alt),
              SizedBox(width: 10),
              Text('Update from an ISO file', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            ]),
            const SizedBox(height: 6),
            Text('Download a newer NeneOS .iso, choose it here and restart. Accounts, files, apps and settings are kept; '
                'the update also becomes the new recovery image.',
                style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: _isoCtl,
                  decoration: const InputDecoration(isDense: true, hintText: '/home/…/Downloads/neneos-x.y-amd64.iso', border: OutlineInputBorder()),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton(
                onPressed: hasRec
                    ? () {
                        final iso = _isoCtl.text.trim();
                        if (iso.isEmpty || !File(iso).existsSync()) {
                          NeneOS.I.notify('Update', 'Choose the NeneOS .iso file first.', icon: Icons.error_outline);
                          return;
                        }
                        _adminPassword(context).then((pw) {
                          if (pw == null || !mounted) return;
                          _start('stage', 'Preparing the update',
                              ['stage-update', iso, '--admin', NeneOS.I.user!.username, '--password', pw]);
                        });
                      }
                    : null,
                child: const Text('Prepare update'),
              ),
            ]),
          ]),
        ),
      ),
      const SizedBox(height: 12),
      Material(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          leading: const Icon(Icons.healing),
          title: const Text('Restart into NeneOS Recovery'),
          subtitle: Text(hasRec
              ? 'Repair or restore this system from its recovery image (NeneOS ${inst?['version'] ?? ''}). '
                  'Also in the boot menu as “NeneOS Recovery”.'
              : 'This installation has no recovery image.'),
          trailing: FilledButton.tonal(
            onPressed: hasRec
                ? () async {
                    final out = (await InstallerService.call(['reboot-recovery'])).join('\n');
                    if (out.contains('DONE')) {
                      NeneOS.I.power('reboot');
                    } else {
                      NeneOS.I.notify('Recovery', out.replaceAll('ERROR ', '').trim(), icon: Icons.error_outline);
                    }
                  }
                : null,
            child: const Text('Restart'),
          ),
        ),
      ),
      if (inst != null) ...[
        const SizedBox(height: 16),
        Text('Installed ${inst['installed'] ?? ''} on ${inst['disk'] ?? ''} · ${inst['efi'] == true ? 'UEFI' : 'BIOS'}'
            '${inst['updated'] != null ? ' · updated ${inst['updated']}' : ''}',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
      ],
    ]);
  }
}

/// A disk's layout as a bar: partitions and free space to scale.
class _PartitionBar extends StatelessWidget {
  const _PartitionBar({required this.disk, this.selected, this.height = 22, this.labels = false});
  final Disk disk;
  final String? selected;
  final double height;
  final bool labels;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final total = disk.size <= 0 ? 1 : disk.size;
    // segments in disk order: partitions and free areas
    final segs = <(int start, int size, DiskPart? part)>[
      for (final p in disk.parts) (p.start * disk.sector, p.size, p),
      for (final f in disk.free) (f.$1, f.$2 - f.$1, null),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    Color colorOf(DiskPart? p) {
      if (p == null) return Colors.transparent;
      if (p.isEsp || p.isBiosBoot) return const Color(0xFF8A94A6);
      if (p.isWindows) return const Color(0xFF4C9AFF);
      if (p.label == 'NENE-ROOT' || p.label == 'NENE-RECOVERY') return _pink;
      if (p.fstype.startsWith('ext') || p.fstype == 'btrfs' || p.fstype == 'xfs') return const Color(0xFFF5A524);
      if (p.isSwap) return const Color(0xFFB07CFF);
      return const Color(0xFF3DDC84);
    }

    if (segs.isEmpty) {
      return Container(
        height: height,
        alignment: Alignment.center,
        decoration: BoxDecoration(border: Border.all(color: scheme.outlineVariant), borderRadius: BorderRadius.circular(6)),
        child: Text('Empty disk', style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          height: height,
          child: Row(children: [
            for (final s in segs)
              Expanded(
                flex: (s.$2 * 1000 ~/ total).clamp(6, 1000),
                child: Tooltip(
                  message: s.$3 == null
                      ? 'Free space · ${InstallerService.size(s.$2)}'
                      : '${s.$3!.name} · ${s.$3!.describe} · ${InstallerService.size(s.$2)}',
                  child: Container(
                    margin: const EdgeInsets.only(right: 1.5),
                    decoration: BoxDecoration(
                      color: s.$3 == null ? scheme.surfaceContainerHighest.withValues(alpha: 0.5) : colorOf(s.$3).withValues(alpha: 0.85),
                      border: selected != null && s.$3?.path == selected ? Border.all(color: Colors.white, width: 2) : null,
                    ),
                    alignment: Alignment.center,
                    child: height >= 30 && s.$2 * 8 > total
                        ? Text(s.$3?.name ?? 'free',
                            overflow: TextOverflow.clip,
                            maxLines: 1,
                            style: TextStyle(fontSize: 11, color: s.$3 == null ? scheme.onSurfaceVariant : Colors.black87))
                        : null,
                  ),
                ),
              ),
          ]),
        ),
      ),
      if (labels) ...[
        const SizedBox(height: 8),
        Wrap(spacing: 14, runSpacing: 4, children: [
          for (final s in segs)
            Row(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: s.$3 == null ? scheme.surfaceContainerHighest : colorOf(s.$3),
                  borderRadius: BorderRadius.circular(2),
                  border: s.$3 == null ? Border.all(color: scheme.outlineVariant) : null,
                ),
              ),
              const SizedBox(width: 5),
              Text('${s.$3 == null ? 'Free' : '${s.$3!.name} ${s.$3!.describe}'} · ${InstallerService.size(s.$2)}',
                  style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant)),
            ]),
        ]),
      ],
    ]);
  }
}


/// The signed-in administrator's password, for changes to the installed
/// system (checked by the root side, not here). Null: cancelled / not one.
Future<String?> _adminPassword(BuildContext context) async {
  final u = NeneOS.I.user;
  if (u == null || !u.isAdmin || u.isGuest) {
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.admin_panel_settings_outlined),
        title: const Text('Administrators only'),
        content: const Text('Updating NeneOS from a file needs an administrator. Sign in as one and try again.'),
        actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
      ),
    );
    return null;
  }
  final ctl = TextEditingController();
  final r = await showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      icon: const Icon(Icons.shield_outlined),
      title: const Text('Administrator permission'),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Replacing the system from an ISO file. Enter the password of ${u.displayName} (${u.username}).'),
          const SizedBox(height: 14),
          TextField(
            controller: ctl,
            autofocus: true,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'Password', border: OutlineInputBorder()),
            onSubmitted: (v) => Navigator.pop(c, v),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, ctl.text), child: const Text('Continue')),
      ],
    ),
  );
  ctl.dispose();
  return (r == null || r.isEmpty) ? null : r;
}
