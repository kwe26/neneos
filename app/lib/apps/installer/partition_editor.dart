import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/installer.dart';

const _mib = 1048576;

/// Filesystems the installer can create (see nene-installer FS_TOOLS).
const partitionFs = <String, String>{
  'ext4': 'ext4 (Linux)',
  'fat32': 'FAT32',
  'exfat': 'exFAT',
  'ntfs': 'NTFS (Windows)',
  'swap': 'Swap',
  'none': 'Leave unformatted',
};

/// One partition in the planned layout: existing (ref is its /dev path) or
/// new (ref "newN").
class PlanPart {
  PlanPart({
    required this.ref,
    required this.disk,
    required this.start,
    required this.size,
    required this.fs,
    this.label = '',
    this.flag = '',
    this.orig,
  });

  final String ref, disk;
  int start, size; // bytes
  String fs; // ext4 / fat32 / … for new parts; lsblk fstype for existing ones
  String label;
  String flag; // esp / bios / ''
  final DiskPart? orig;
  String? formatTo; // existing partition to be formatted

  bool get isNew => orig == null;
  String get name => isNew ? 'New' : ref.split('/').last;
  bool get isEsp => flag == 'esp' || (orig?.isEsp ?? false);
  bool get isBios => flag == 'bios' || (orig?.isBiosBoot ?? false);

  /// The file system it will have.
  String get effectiveFs => formatTo ?? (isNew ? fs : _fromLsblk(orig!.fstype));

  static String _fromLsblk(String t) => switch (t) {
        'vfat' => 'fat32',
        '' => 'none',
        _ => t,
      };

  String get describe {
    if (isBios) return 'BIOS boot';
    final fsText = switch (effectiveFs) {
      'ext4' => 'ext4',
      'fat32' => 'FAT32',
      'exfat' => 'exFAT',
      'ntfs' => 'NTFS',
      'swap' => 'Swap',
      'none' => 'Unformatted',
      final f => f,
    };
    if (isEsp) return 'EFI system · $fsText';
    if (!isNew && formatTo == null) return orig!.describe;
    return label.isEmpty ? fsText : '$label · $fsText';
  }
}

class PlanDisk {
  PlanDisk(this.disk)
      : pttype = disk.pttype,
        parts = [
          for (final p in disk.parts)
            PlanPart(
              ref: p.path,
              disk: disk.path,
              start: p.start * disk.sector,
              size: p.size,
              fs: p.fstype,
              label: p.label,
              orig: p,
            ),
        ];

  final Disk disk;
  String pttype; // gpt / dos / ''
  bool newTable = false;
  List<PlanPart> parts;
  final deleted = <PlanPart>[];

  String get path => disk.path;

  /// Usable byte range for partitions.
  (int, int) get usable {
    final end = pttype == 'gpt' ? disk.size - _mib : disk.size;
    return (_mib, end);
  }

  /// Unpartitioned areas of at least 16 MiB, in disk order.
  List<(int, int)> get free {
    final (lo, hi) = usable;
    final out = <(int, int)>[];
    var cur = lo;
    for (final p in [...parts]..sort((a, b) => a.start.compareTo(b.start))) {
      if (p.start - cur >= 16 * _mib) out.add((cur, p.start));
      if (p.start + p.size > cur) cur = p.start + p.size;
    }
    if (hi - cur >= 16 * _mib) out.add((cur, hi));
    return out;
  }

  bool get changed => newTable || deleted.isNotEmpty || parts.any((p) => p.isNew || p.formatTo != null);
}

/// Planned changes across all disks, plus where NeneOS, the boot loader and
/// swap go. Turned into nene-installer's `--layout custom --plan` JSON.
class PartitionPlan {
  PartitionPlan(ProbeResult p) : disks = [for (final d in p.disks) if (!d.bootMedium && !d.readonly) PlanDisk(d)];

  final List<PlanDisk> disks;
  int _next = 1;
  String? root, esp, swap;
  bool formatEsp = false;

  PlanPart? byRef(String? ref) {
    if (ref == null) return null;
    for (final d in disks) {
      for (final p in d.parts) {
        if (p.ref == ref) return p;
      }
    }
    return null;
  }

  PlanDisk diskOf(PlanPart p) => disks.firstWhere((d) => d.path == p.disk);

  void _forget(String ref) {
    if (root == ref) root = null;
    if (esp == ref) {
      esp = null;
      formatEsp = false;
    }
    if (swap == ref) swap = null;
  }

  void newTable(PlanDisk d, String type) {
    for (final p in d.parts) {
      _forget(p.ref);
    }
    d.deleted.clear();
    d.parts = [];
    d.newTable = true;
    d.pttype = type;
  }

  void delete(PlanPart p) {
    final d = diskOf(p);
    _forget(p.ref);
    d.parts.remove(p);
    if (!p.isNew && !d.newTable) d.deleted.add(p);
  }

  PlanPart create(PlanDisk d, int start, int size, String fs, {String label = '', String flag = ''}) {
    final p = PlanPart(ref: 'new${_next++}', disk: d.path, start: start, size: size, fs: fs, label: label, flag: flag);
    d.parts.add(p);
    d.parts.sort((a, b) => a.start.compareTo(b.start));
    return p;
  }

  void format(PlanPart p, String? fs) {
    if (p.isNew) {
      if (fs != null) p.fs = fs;
    } else {
      p.formatTo = fs;
    }
  }

  void reset(ProbeResult probe) {
    final fresh = PartitionPlan(probe);
    disks
      ..clear()
      ..addAll(fresh.disks);
    root = esp = swap = null;
    formatEsp = false;
  }

  bool get changed => disks.any((d) => d.changed);

  /// What's wrong, if anything ([needRoot]: bytes NeneOS needs).
  List<String> problems({required bool efi, required int needRoot}) {
    final out = <String>[];
    final r = byRef(root);
    if (r == null) {
      out.add('Choose a partition for NeneOS: select one and pick “Install NeneOS here”, or create one in free space.');
    } else {
      if (r.size < needRoot) {
        out.add('The NeneOS partition is ${InstallerService.size(r.size)}; it needs at least ${InstallerService.size(needRoot)}.');
      }
      if (r.isEsp || r.isBios) out.add('NeneOS can’t go on a boot partition.');
    }
    if (efi) {
      final e = byRef(esp);
      if (e == null) {
        out.add('This PC starts in UEFI mode: choose or create an EFI system partition (FAT32, 100 MB or more).');
      } else {
        if (e.size < 32 * _mib) out.add('The EFI system partition is too small (32 MB at least; 300 MB or more is better).');
        if (e.effectiveFs != 'fat32' && !formatEsp) out.add('The EFI system partition must be FAT32: turn on “Format it”.');
      }
    } else if (r != null) {
      final d = diskOf(r);
      if (d.pttype == 'gpt' && !d.parts.any((p) => p.isBios)) {
        out.add('This PC starts in BIOS mode and ${d.disk.name} uses GPT: create a 1 MB “BIOS boot” partition on it.');
      }
    }
    final s = byRef(swap);
    if (s != null && (s.ref == root || s.ref == esp)) out.add('Swap needs a partition of its own.');
    for (final d in disks) {
      if (d.pttype == 'dos' && d.parts.length > 4) out.add('${d.disk.name} uses MBR, which holds at most four partitions.');
    }
    return out;
  }

  /// The plan for nene-installer.
  String toJson() {
    final ops = <Map<String, Object?>>[];
    for (final d in disks) {
      if (d.newTable) ops.add({'op': 'table', 'disk': d.path, 'type': d.pttype == 'dos' ? 'msdos' : 'gpt'});
    }
    for (final d in disks) {
      // deleting from the end keeps the other partitions' numbers valid
      for (final p in [...d.deleted]..sort((a, b) => b.start.compareTo(a.start))) {
        ops.add({'op': 'delete', 'part': p.ref});
      }
    }
    for (final d in disks) {
      for (final p in d.parts.where((p) => p.isNew)) {
        ops.add({
          'op': 'create',
          'id': p.ref,
          'disk': d.path,
          'start': p.start,
          'end': p.start + p.size,
          'fs': p.isBios ? 'none' : p.fs,
          'label': p.label,
          'flag': p.flag,
        });
      }
    }
    for (final d in disks) {
      for (final p in d.parts.where((p) => !p.isNew && p.formatTo != null)) {
        ops.add({'op': 'format', 'part': p.ref, 'fs': p.formatTo, 'label': p.label});
      }
    }
    return jsonEncode({'ops': ops, 'root': root, 'esp': esp, 'swap': swap, 'formatEsp': formatEsp});
  }

  /// One line per change, for the review page.
  List<(IconData, String, bool)> describe() {
    final out = <(IconData, String, bool)>[];
    for (final d in disks) {
      if (d.newTable) {
        out.add((Icons.delete_forever_outlined,
            'Erase all of ${d.disk.name} and create a new ${d.pttype == 'dos' ? 'MBR' : 'GPT'} partition table', true));
      }
      for (final p in d.deleted) {
        out.add((Icons.delete_forever_outlined, 'Delete ${p.name} (${p.orig!.describe}, ${InstallerService.size(p.size)})', true));
      }
      for (final p in d.parts.where((p) => p.isNew)) {
        out.add((Icons.add_box_outlined, 'Create on ${d.disk.name}: ${p.describe}, ${InstallerService.size(p.size)}', false));
      }
      for (final p in d.parts.where((p) => !p.isNew && p.formatTo != null)) {
        out.add((Icons.delete_forever_outlined, 'Format ${p.name} as ${partitionFs[p.formatTo] ?? p.formatTo}', true));
      }
    }
    final r = byRef(root), e = byRef(esp), s = byRef(swap);
    if (r != null) out.add((Icons.download_for_offline_outlined, 'Install NeneOS on ${_where(r)} (formatted as ext4)', !r.isNew));
    if (e != null) {
      out.add((
        Icons.rocket_launch_outlined,
        e.isNew
            ? 'Boot loader on the new ${InstallerService.size(e.size)} EFI system partition on ${diskOf(e).disk.name}'
            : 'Boot loader on the EFI system partition ${e.name}${formatEsp ? ' (formatted first)' : ' (other systems’ boot files stay)'}',
        formatEsp && !e.isNew,
      ));
    }
    if (s != null) out.add((Icons.memory, 'Use ${_where(s)} as swap', false));
    return out;
  }

  String _where(PlanPart p) => p.isNew ? 'the new ${InstallerService.size(p.size)} partition on ${diskOf(p).disk.name}' : p.name;
}

/// Advanced partitioning: see and change the partitions of every disk, and
/// choose where NeneOS, the boot loader and swap go. Nothing is written until
/// Install is pressed.
class PartitionEditor extends StatefulWidget {
  const PartitionEditor({super.key, required this.plan, required this.probe, required this.needRoot, required this.onChanged, this.initialDisk});

  final PartitionPlan plan;
  final ProbeResult probe;
  final int needRoot;
  final VoidCallback onChanged;
  final String? initialDisk;

  @override
  State<PartitionEditor> createState() => _PartitionEditorState();
}

class _PartitionEditorState extends State<PartitionEditor> {
  late String? diskPath = widget.plan.disks.any((d) => d.path == widget.initialDisk)
      ? widget.initialDisk
      : widget.plan.disks.firstOrNull?.path;
  String? selected; // ref, or "free:<start>"

  PartitionPlan get plan => widget.plan;
  PlanDisk? get disk => plan.disks.where((d) => d.path == diskPath).firstOrNull;

  void _changed() {
    setState(() {});
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final d = disk;
    if (d == null) {
      return Text('No disk can be changed here.', style: TextStyle(color: scheme.onSurfaceVariant));
    }
    final rows = <(int, int, PlanPart?)>[
      for (final p in d.parts) (p.start, p.size, p),
      for (final f in d.free) (f.$1, f.$2 - f.$1, null),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    final problems = plan.problems(efi: widget.probe.efi, needRoot: widget.needRoot);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: Wrap(spacing: 6, runSpacing: 6, children: [
            for (final x in plan.disks)
              ChoiceChip(
                avatar: Icon(x.disk.icon, size: 16),
                label: Text('${x.disk.name} · ${InstallerService.size(x.disk.size)}${x.changed ? ' •' : ''}'),
                selected: x.path == diskPath,
                onSelected: (_) => setState(() {
                  diskPath = x.path;
                  selected = null;
                }),
              ),
          ]),
        ),
        PopupMenuButton<String>(
          tooltip: 'More',
          icon: const Icon(Icons.more_vert),
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'gpt', child: Text('New GPT partition table…')),
            const PopupMenuItem(value: 'dos', child: Text('New MBR partition table…')),
            const PopupMenuDivider(),
            PopupMenuItem(value: 'reset', enabled: plan.changed || plan.root != null, child: const Text('Undo all changes')),
          ],
          onSelected: (v) async {
            if (v == 'reset') {
              plan.reset(widget.probe);
              selected = null;
              _changed();
              return;
            }
            final ok = await _confirm(
              'New ${v == 'gpt' ? 'GPT' : 'MBR'} partition table on ${d.disk.name}?',
              'Every partition on ${d.disk.title} (${InstallerService.size(d.disk.size)}) is deleted when you press Install. '
                  '${v == 'gpt' ? 'GPT is right for almost every PC.' : 'MBR is only for old BIOS PCs; it holds at most four partitions.'}',
              'Use a new table',
            );
            if (ok) {
              plan.newTable(d, v);
              selected = null;
              _changed();
            }
          },
        ),
      ]),
      const SizedBox(height: 10),
      Text(
        '${d.disk.title} · ${d.pttype.isEmpty ? 'no partition table' : d.pttype == 'gpt' ? 'GPT' : 'MBR'}${d.newTable ? ' (new)' : ''}',
        style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
      ),
      const SizedBox(height: 6),
      _bar(d, rows, scheme),
      const SizedBox(height: 10),
      Material(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: Column(children: [
          if (d.pttype.isEmpty && !d.newTable)
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('This disk has no partition table'),
              subtitle: const Text('Create one with ⋮ › New GPT partition table.'),
            ),
          for (final r in rows) _row(d, r, scheme),
        ]),
      ),
      const SizedBox(height: 8),
      _actions(d, scheme),
      const SizedBox(height: 10),
      if (widget.probe.efi && plan.byRef(plan.esp) != null && !plan.byRef(plan.esp)!.isNew)
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          value: plan.formatEsp,
          onChanged: (v) {
            plan.formatEsp = v;
            _changed();
          },
          title: Text('Format the EFI system partition ${plan.byRef(plan.esp)!.name}'),
          subtitle: const Text('Leave off to keep other systems’ boot loaders (Windows, other Linux) on it.'),
        ),
      for (final pr in problems)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.error_outline, size: 18, color: scheme.error),
            const SizedBox(width: 8),
            Expanded(child: Text(pr, style: TextStyle(fontSize: 12.5, color: scheme.error))),
          ]),
        ),
      if (problems.isEmpty)
        Row(children: [
          const Icon(Icons.check_circle_outline, size: 18, color: Color(0xFF3DDC84)),
          const SizedBox(width: 8),
          Text('Ready. Changes are made when you press Install.', style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
        ]),
    ]);
  }

  Color _color(PlanPart? p) {
    if (p == null) return Colors.transparent;
    if (p.ref == plan.root) return const Color(0xFFFF8FB1);
    if (p.isEsp || p.isBios) return const Color(0xFF8A94A6);
    return switch (p.effectiveFs) {
      'ntfs' || 'BitLocker' => const Color(0xFF4C9AFF),
      'ext4' || 'btrfs' || 'xfs' => const Color(0xFFF5A524),
      'swap' => const Color(0xFFB07CFF),
      'none' => const Color(0xFF6B6B78),
      _ => const Color(0xFF3DDC84),
    };
  }

  String _key(int start, PlanPart? p) => p?.ref ?? 'free:$start';

  Widget _bar(PlanDisk d, List<(int, int, PlanPart?)> rows, ColorScheme scheme) {
    final total = d.disk.size <= 0 ? 1 : d.disk.size;
    if (rows.isEmpty) {
      return Container(
        height: 34,
        alignment: Alignment.center,
        decoration: BoxDecoration(border: Border.all(color: scheme.outlineVariant), borderRadius: BorderRadius.circular(6)),
        child: Text('Empty', style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(
        height: 34,
        child: Row(children: [
          for (final r in rows)
            Expanded(
              flex: (r.$2 * 1000 ~/ total).clamp(8, 1000),
              child: GestureDetector(
                onTap: () => setState(() => selected = _key(r.$1, r.$3)),
                child: Container(
                  margin: const EdgeInsets.only(right: 1.5),
                  decoration: BoxDecoration(
                    color: r.$3 == null ? scheme.surfaceContainerHighest.withValues(alpha: 0.5) : _color(r.$3).withValues(alpha: 0.85),
                    border: selected == _key(r.$1, r.$3) ? Border.all(color: Colors.white, width: 2) : null,
                  ),
                  alignment: Alignment.center,
                  child: r.$2 * 10 > total
                      ? Text(r.$3?.name ?? 'free',
                          maxLines: 1,
                          overflow: TextOverflow.clip,
                          style: TextStyle(fontSize: 11, color: r.$3 == null ? scheme.onSurfaceVariant : Colors.black87))
                      : null,
                ),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _row(PlanDisk d, (int, int, PlanPart?) r, ColorScheme scheme) {
    final p = r.$3;
    final key = _key(r.$1, p);
    final roles = <String>[
      if (p != null && p.ref == plan.root) 'NeneOS',
      if (p != null && p.ref == plan.esp) 'Boot loader',
      if (p != null && p.ref == plan.swap) 'Swap',
      if (p != null && p.isNew) 'new',
      if (p != null && p.formatTo != null) 'will be formatted',
    ];
    return InkWell(
      onTap: () => setState(() => selected = key),
      onDoubleTap: () {
        selected = key;
        p == null ? _create(d, r.$1, r.$1 + r.$2) : _menu(d, p);
      },
      child: Container(
        color: selected == key ? scheme.primary.withValues(alpha: 0.12) : null,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: Row(children: [
          Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              color: p == null ? null : _color(p),
              border: p == null ? Border.all(color: scheme.outlineVariant) : null,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(width: 96, child: Text(p?.name ?? 'Free space', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13))),
          Expanded(
            child: Text(p?.describe ?? 'Unpartitioned', overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
          ),
          for (final role in roles)
            Container(
              margin: const EdgeInsets.only(left: 6),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: role == 'will be formatted' ? scheme.errorContainer : const Color(0xFFFF8FB1).withValues(alpha: 0.22),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(role, style: const TextStyle(fontSize: 11)),
            ),
          SizedBox(
            width: 84,
            child: Text(InstallerService.size(r.$2), textAlign: TextAlign.right, style: const TextStyle(fontSize: 13)),
          ),
        ]),
      ),
    );
  }

  Widget _actions(PlanDisk d, ColorScheme scheme) {
    final sel = selected;
    PlanPart? p;
    (int, int)? free;
    if (sel != null && sel.startsWith('free:')) {
      final start = int.parse(sel.substring(5));
      free = d.free.where((f) => f.$1 == start).firstOrNull;
    } else {
      p = plan.byRef(sel);
      if (p != null && p.disk != d.path) p = null;
    }
    final canTable = d.pttype.isNotEmpty;
    return Wrap(spacing: 8, runSpacing: 8, children: [
      FilledButton.tonalIcon(
        onPressed: free != null && canTable ? () => _create(d, free!.$1, free.$2) : null,
        icon: const Icon(Icons.add, size: 18),
        label: const Text('New partition'),
      ),
      OutlinedButton.icon(
        onPressed: p != null && !p.isBios ? () => _setRoot(p!) : null,
        icon: const Icon(Icons.download_for_offline_outlined, size: 18),
        label: const Text('Install NeneOS here'),
      ),
      if (widget.probe.efi)
        OutlinedButton.icon(
          onPressed: p != null && !p.isBios && p.ref != plan.root ? () => _setEsp(p!) : null,
          icon: const Icon(Icons.rocket_launch_outlined, size: 18),
          label: const Text('Use as EFI system'),
        ),
      OutlinedButton.icon(
        onPressed: p != null ? () => _menu(d, p!) : null,
        icon: const Icon(Icons.tune, size: 18),
        label: const Text('More…'),
      ),
      OutlinedButton.icon(
        style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
        onPressed: p != null && !(p.orig?.mounted ?? false) ? () => _delete(p!) : null,
        icon: const Icon(Icons.delete_outline, size: 18),
        label: const Text('Delete'),
      ),
    ]);
  }

  void _setRoot(PlanPart p) {
    if (plan.esp == p.ref) plan.esp = null;
    if (plan.swap == p.ref) plan.swap = null;
    plan.root = p.ref;
    _changed();
  }

  void _setEsp(PlanPart p) {
    if (plan.swap == p.ref) plan.swap = null;
    plan.esp = p.ref;
    plan.formatEsp = p.effectiveFs != 'fat32' && !p.isNew;
    _changed();
  }

  Future<void> _delete(PlanPart p) async {
    if (!p.isNew) {
      final ok = await _confirm('Delete ${p.name}?', '${p.describe}, ${InstallerService.size(p.size)}. '
          'Its files are lost when you press Install.', 'Delete');
      if (!ok) return;
    }
    plan.delete(p);
    selected = null;
    _changed();
  }

  Future<void> _menu(PlanDisk d, PlanPart p) async {
    final box = context.findRenderObject() as RenderBox?;
    final at = box == null ? Offset.zero : box.localToGlobal(box.size.bottomCenter(Offset.zero));
    final v = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy - 260, at.dx, at.dy),
      items: [
        PopupMenuItem(value: 'root', enabled: !p.isBios, child: const Text('Install NeneOS here')),
        if (widget.probe.efi) PopupMenuItem(value: 'esp', enabled: !p.isBios, child: const Text('Use as EFI system partition')),
        PopupMenuItem(value: 'swap', enabled: !p.isBios && !p.isEsp, child: const Text('Use as swap')),
        if (p.ref == plan.root || p.ref == plan.esp || p.ref == plan.swap) const PopupMenuItem(value: 'none', child: Text('Don’t use')),
        const PopupMenuDivider(),
        PopupMenuItem(value: 'format', enabled: !(p.orig?.mounted ?? false), child: const Text('Format…')),
        if (!p.isNew && p.formatTo != null) const PopupMenuItem(value: 'keep', child: Text('Don’t format')),
        PopupMenuItem(value: 'delete', enabled: !(p.orig?.mounted ?? false), child: const Text('Delete')),
      ],
    );
    switch (v) {
      case 'root':
        _setRoot(p);
      case 'esp':
        _setEsp(p);
      case 'swap':
        if (plan.root == p.ref) plan.root = null;
        if (plan.esp == p.ref) plan.esp = null;
        plan.swap = p.ref;
        if (p.effectiveFs != 'swap') plan.format(p, 'swap');
        _changed();
      case 'none':
        if (plan.root == p.ref) plan.root = null;
        if (plan.esp == p.ref) plan.esp = null;
        if (plan.swap == p.ref) plan.swap = null;
        _changed();
      case 'format':
        final r = await _formatDialog(p);
        if (r != null) {
          plan.format(p, r.$1);
          p.label = r.$2;
          _changed();
        }
      case 'keep':
        plan.format(p, null);
        _changed();
      case 'delete':
        await _delete(p);
    }
  }

  Future<(String, String)?> _formatDialog(PlanPart p) async {
    var fs = p.effectiveFs == 'none' || !partitionFs.containsKey(p.effectiveFs) ? 'ext4' : p.effectiveFs;
    final label = TextEditingController(text: p.label);
    final r = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text('Format ${p.name}'),
          content: SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Everything on it is erased when you press Install.', style: TextStyle(color: Theme.of(c).colorScheme.onSurfaceVariant)),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                initialValue: fs,
                decoration: const InputDecoration(labelText: 'File system', border: OutlineInputBorder()),
                items: [for (final e in partitionFs.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                onChanged: (v) => set(() => fs = v ?? fs),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: label,
                decoration: const InputDecoration(labelText: 'Name (optional)', border: OutlineInputBorder()),
                inputFormatters: [LengthLimitingTextInputFormatter(16)],
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Format')),
          ],
        ),
      ),
    );
    final text = label.text.trim();
    label.dispose();
    return r == true ? (fs, text) : null;
  }

  Future<void> _create(PlanDisk d, int start, int end) async {
    final maxMb = (end - start) ~/ _mib;
    var use = plan.root == null ? 'root' : (widget.probe.efi && plan.esp == null ? 'esp' : 'data');
    var fs = 'ext4';
    String defaultMb(String u) => switch (u) {
          'esp' => '${maxMb < 512 ? maxMb : 512}',
          'bios' => '1',
          'swap' => '${maxMb < 4096 ? maxMb : 4096}',
          _ => '$maxMb',
        };
    final size = TextEditingController(text: defaultMb(use));
    final label = TextEditingController();
    String? err;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('New partition'),
          content: SizedBox(
            width: 400,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('In ${InstallerService.size(end - start)} of free space on ${d.disk.name}.',
                  style: TextStyle(color: Theme.of(c).colorScheme.onSurfaceVariant)),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                initialValue: use,
                decoration: const InputDecoration(labelText: 'Use as', border: OutlineInputBorder()),
                items: [
                  const DropdownMenuItem(value: 'root', child: Text('NeneOS (system, ext4)')),
                  if (widget.probe.efi) const DropdownMenuItem(value: 'esp', child: Text('EFI system partition (FAT32)')),
                  if (d.pttype == 'gpt') const DropdownMenuItem(value: 'bios', child: Text('BIOS boot (1 MB, for BIOS PCs)')),
                  const DropdownMenuItem(value: 'swap', child: Text('Swap')),
                  const DropdownMenuItem(value: 'data', child: Text('Data / other system')),
                ],
                onChanged: (v) => set(() {
                  use = v ?? use;
                  size.text = defaultMb(use);
                  err = null;
                }),
              ),
              if (use == 'data') ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: fs,
                  decoration: const InputDecoration(labelText: 'File system', border: OutlineInputBorder()),
                  items: [
                    for (final e in partitionFs.entries)
                      if (e.key != 'swap') DropdownMenuItem(value: e.key, child: Text(e.value)),
                  ],
                  onChanged: (v) => set(() => fs = v ?? fs),
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: size,
                enabled: use != 'bios',
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: InputDecoration(
                  labelText: 'Size (MB)',
                  helperText: 'Up to $maxMb MB',
                  errorText: err,
                  border: const OutlineInputBorder(),
                  suffix: TextButton(onPressed: () => set(() => size.text = '$maxMb'), child: const Text('All')),
                ),
              ),
              if (use == 'data') ...[
                const SizedBox(height: 12),
                TextField(
                  controller: label,
                  decoration: const InputDecoration(labelText: 'Name (optional)', border: OutlineInputBorder()),
                  inputFormatters: [LengthLimitingTextInputFormatter(16)],
                ),
              ],
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final mb = int.tryParse(size.text) ?? 0;
                if (mb < 1 || mb > maxMb) {
                  set(() => err = 'Between 1 and $maxMb MB');
                  return;
                }
                Navigator.pop(c, true);
              },
              child: const Text('Create'),
            ),
          ],
        ),
      ),
    );
    final mb = int.tryParse(size.text) ?? 0;
    final name = label.text.trim();
    size.dispose();
    label.dispose();
    if (ok != true) return;
    final bytes = mb >= maxMb ? end - start : mb * _mib;
    final p = switch (use) {
      'root' => plan.create(d, start, bytes, 'ext4', label: 'NENE-ROOT'),
      'esp' => plan.create(d, start, bytes, 'fat32', label: 'NENE-EFI', flag: 'esp'),
      'bios' => plan.create(d, start, bytes, 'none', flag: 'bios'),
      'swap' => plan.create(d, start, bytes, 'swap'),
      _ => plan.create(d, start, bytes, fs, label: name),
    };
    if (use == 'root') plan.root = p.ref;
    if (use == 'esp') {
      plan.esp = p.ref;
      plan.formatEsp = false;
    }
    if (use == 'swap') plan.swap = p.ref;
    selected = p.ref;
    _changed();
  }

  Future<bool> _confirm(String title, String body, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          icon: Icon(Icons.warning_amber_rounded, color: Theme.of(c).colorScheme.error),
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error),
              onPressed: () => Navigator.pop(c, true),
              child: Text(action),
            ),
          ],
        ),
      ) ==
      true;
}
