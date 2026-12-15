import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../core/os.dart';
import '../core/system_info.dart';
import '../wm/wm.dart';
import 'files/fs.dart' show formatSize;
import 'settings/common.dart' show confirm;

/// Dev Containers: Ubuntu systems with their own apt and their own virtual
/// disk, run with bubblewrap. Root in a container is not root on NeneOS.
/// This app is a front end for the `devcon` command.
class DevconApp extends StatefulWidget {
  const DevconApp({super.key, required this.window});
  final WinEntry window;

  @override
  State<DevconApp> createState() => _DevconAppState();
}

class _Container {
  _Container(Map<String, dynamic> j)
      : name = j['name'] as String,
        suite = j['suite'] as String? ?? '?',
        size = (j['size'] as num?)?.toInt() ?? 0,
        used = (j['used'] as num?)?.toInt() ?? 0,
        sessions = (j['sessions'] as num?)?.toInt() ?? 0,
        mounted = j['mounted'] == true,
        building = j['building'] == true,
        created = DateTime.fromMillisecondsSinceEpoch(((j['created'] as num?)?.toInt() ?? 0) * 1000);
  final String name, suite;
  final int size, used, sessions;
  final bool mounted, building;
  final DateTime created;
}

class _DevconAppState extends State<DevconApp> {
  static const devcon = '/usr/bin/devcon';
  NeneOS get os => NeneOS.I;

  List<_Container>? _list;
  List<String> _suites = const ['resolute'];
  int _free = 0;
  String? _error;
  Timer? _poll;

  // a container being created
  String? _creating;
  final _log = <String>[];
  final _logScroll = ScrollController();
  bool _createFailed = false;

  @override
  void initState() {
    super.initState();
    _refresh();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _refresh());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final r = await Process.run(devcon, ['list', '--json']);
      if (r.exitCode != 0) throw (r.stderr as String).trim().isEmpty ? 'devcon failed' : (r.stderr as String).trim();
      final j = jsonDecode((r.stdout as String).trim()) as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _error = null;
        _list = [for (final c in j['containers'] as List) _Container(c as Map<String, dynamic>)];
        _suites = [for (final s in j['suites'] as List? ?? const ['resolute']) s as String];
        _free = (j['free'] as num?)?.toInt() ?? 0;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _create() async {
    final r = await showDialog<(String, String, int)>(context: context, builder: (_) => _CreateDialog(suites: _suites, free: _free, taken: {
      for (final c in _list ?? <_Container>[]) c.name,
    }));
    if (r == null) return;
    final (name, suite, size) = r;
    setState(() {
      _creating = name;
      _createFailed = false;
      _log.clear();
    });
    final p = await Process.start(devcon, ['create', name, '--size', '$size', '--release', suite]);
    void add(String l) {
      if (!mounted) return;
      setState(() => _log.add(l));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_logScroll.hasClients) _logScroll.jumpTo(_logScroll.position.maxScrollExtent);
      });
    }

    p.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(add);
    p.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(add);
    final code = await p.exitCode;
    if (!mounted) return;
    setState(() {
      _createFailed = code != 0;
      if (code == 0) _creating = null;
    });
    if (code == 0) {
      os.notify('Container “$name” is ready', 'Open it to get a root shell with its own apt.', icon: Icons.inventory_2_outlined);
    }
    _refresh();
  }

  void _open(_Container c) {
    os.openApp('terminal', args: {
      'cwd': os.userHome,
      'command': [devcon, 'enter', c.name],
      'title': c.name,
    });
    Timer(const Duration(seconds: 1), _refresh);
  }

  Future<void> _run(List<String> args, String done) async {
    final r = await Process.run(devcon, args);
    final text = ((r.stdout as String) + (r.stderr as String)).split('\n').where((l) => l.trim().isNotEmpty).join('\n');
    os.notify(r.exitCode == 0 ? done : 'Dev Containers', text, icon: r.exitCode == 0 ? Icons.check_circle_outline : Icons.error_outline);
    _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final list = _list;
    return Material(
      color: scheme.surface,
      child: Column(children: [
        Container(
          padding: const EdgeInsets.fromLTRB(24, 20, 20, 16),
          child: Row(children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(12)),
              child: Icon(Icons.inventory_2_outlined, color: scheme.onPrimaryContainer),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Dev Containers', style: Theme.of(context).textTheme.titleLarge),
                Text('Ubuntu systems with their own apt and virtual disk. Root inside, nobody outside.',
                    style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13)),
              ]),
            ),
            FilledButton.icon(
              onPressed: _creating != null && !_createFailed ? null : _create,
              icon: const Icon(Icons.add),
              label: const Text('New container'),
            ),
          ]),
        ),
        if (SystemInfo.isLiveSession)
          _banner(scheme, Icons.usb, 'NeneOS is running from the USB stick: containers are kept in memory and are lost when you shut down.'),
        if (_error != null) _banner(scheme, Icons.error_outline, 'The Dev Containers service isn’t answering: $_error', error: true),
        if (_creating != null) _progress(scheme),
        Expanded(
          child: list == null
              ? const Center(child: CircularProgressIndicator())
              : list.where((c) => !c.building).isEmpty && _creating == null
                  ? _empty(scheme)
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                      children: [for (final c in list.where((c) => !c.building)) _card(c, scheme)],
                    ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
          decoration: BoxDecoration(border: Border(top: BorderSide(color: scheme.outlineVariant))),
          child: Row(children: [
            Icon(Icons.terminal, size: 16, color: scheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'In Terminal: devcon enter NAME opens the container’s root shell in the current folder (shared at the same path).',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Text('${formatSize(_free)} free', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          ]),
        ),
      ]),
    );
  }

  Widget _banner(ColorScheme scheme, IconData icon, String text, {bool error = false}) => Container(
        margin: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: error ? scheme.errorContainer : scheme.secondaryContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(children: [
          Icon(icon, size: 20, color: error ? scheme.onErrorContainer : scheme.onSecondaryContainer),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: TextStyle(color: error ? scheme.onErrorContainer : scheme.onSecondaryContainer))),
        ]),
      );

  Widget _empty(ColorScheme scheme) => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.inventory_2_outlined, size: 64, color: scheme.outline),
          const SizedBox(height: 12),
          Text('No containers yet', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          SizedBox(
            width: 460,
            child: Text(
              'A container is a separate Ubuntu with its own packages (apt install anything), on its own virtual disk. '
              'Its graphical apps open as NeneOS windows.',
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.tonalIcon(onPressed: _create, icon: const Icon(Icons.add), label: const Text('Create one')),
        ]),
      );

  Widget _progress(ColorScheme scheme) => Container(
        margin: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: scheme.surfaceContainerHigh, borderRadius: BorderRadius.circular(14)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            if (!_createFailed)
              const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.5))
            else
              Icon(Icons.error_outline, color: scheme.error, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(_createFailed ? 'Couldn’t create “$_creating”' : 'Creating “$_creating”…',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            if (_createFailed) TextButton(onPressed: () => setState(() => _creating = null), child: const Text('Dismiss')),
          ]),
          const SizedBox(height: 10),
          Container(
            height: 120,
            width: double.infinity,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: const Color(0xFF14111A), borderRadius: BorderRadius.circular(8)),
            child: ListView.builder(
              controller: _logScroll,
              itemCount: _log.length,
              itemBuilder: (_, i) => Text(_log[i],
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12, color: Color(0xFFD8D0DE))),
            ),
          ),
        ]),
      );

  Widget _card(_Container c, ColorScheme scheme) {
    final state = c.sessions > 0
        ? '${c.sessions} terminal${c.sessions == 1 ? '' : 's'} open'
        : (c.mounted ? 'Ready' : 'Stopped');
    final frac = c.size == 0 ? 0.0 : (c.used / c.size).clamp(0.0, 1.0);
    return Card(
      elevation: 0,
      color: scheme.surfaceContainerLow,
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: scheme.outlineVariant)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(color: const Color(0xFFE95420), borderRadius: BorderRadius.circular(12)),
            child: const Icon(Icons.terminal, color: Colors.white),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(
                  child: Text(c.name,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
                ),
                const SizedBox(width: 8),
                _chip(scheme, state, c.sessions > 0),
              ]),
              const SizedBox(height: 2),
              Text('Ubuntu ${c.suite} · created ${c.created.day}/${c.created.month}/${c.created.year}',
                  style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              const SizedBox(height: 8),
              Row(children: [
                SizedBox(
                  width: 180,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(value: frac, minHeight: 6, backgroundColor: scheme.surfaceContainerHighest),
                  ),
                ),
                const SizedBox(width: 10),
                Text('${formatSize(c.used)} of ${formatSize(c.size)} disk', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              ]),
            ]),
          ),
          const SizedBox(width: 12),
          FilledButton.icon(onPressed: () => _open(c), icon: const Icon(Icons.terminal, size: 18), label: const Text('Open')),
          const SizedBox(width: 4),
          PopupMenuButton<String>(
            tooltip: 'More',
            onSelected: (v) async {
              if (v == 'stop') _run(['stop', c.name], 'Stopped “${c.name}”');
              if (v == 'delete' &&
                  await confirm(context, 'Delete “${c.name}”?',
                      'Its virtual disk is deleted, with everything installed and stored in the container. '
                      'Files in shared folders stay.',
                      ok: 'Delete', danger: true)) {
                _run(['delete', c.name], 'Deleted “${c.name}”');
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(value: 'stop', enabled: c.mounted, child: const Text('Stop (close its terminals)')),
              const PopupMenuItem(value: 'delete', child: Text('Delete…')),
            ],
          ),
        ]),
      ),
    );
  }

  Widget _chip(ColorScheme scheme, String text, bool active) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: active ? scheme.primaryContainer : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(text, style: TextStyle(fontSize: 11, color: active ? scheme.onPrimaryContainer : scheme.onSurfaceVariant)),
      );
}

class _CreateDialog extends StatefulWidget {
  const _CreateDialog({required this.suites, required this.free, required this.taken});
  final List<String> suites;
  final int free;
  final Set<String> taken;

  @override
  State<_CreateDialog> createState() => _CreateDialogState();
}

class _CreateDialogState extends State<_CreateDialog> {
  final _name = TextEditingController(text: 'dev');
  late String _suite = widget.suites.first;
  double _size = 16;

  String? get _problem {
    final n = _name.text;
    if (n.isEmpty) return 'Give it a name';
    if (!RegExp(r'^[a-z][a-z0-9-]{0,30}$').hasMatch(n)) return 'Lowercase letters, digits and “-”, starting with a letter';
    if (widget.taken.contains(n)) return 'There is already a container called “$n”';
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final p = _problem;
    const labels = {'resolute': '26.04 (like NeneOS)', 'questing': '25.10', 'noble': '24.04 LTS', 'jammy': '22.04 LTS'};
    return AlertDialog(
      title: const Text('New container'),
      content: SizedBox(
        width: 440,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(
            controller: _name,
            autofocus: true,
            decoration: InputDecoration(labelText: 'Name', errorText: _name.text.isEmpty ? null : p, helperText: 'Also its host name'),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            initialValue: _suite,
            decoration: const InputDecoration(labelText: 'Ubuntu release'),
            items: [for (final s in widget.suites) DropdownMenuItem(value: s, child: Text('${labels[s] ?? s} · $s'))],
            onChanged: (v) => setState(() => _suite = v ?? _suite),
          ),
          const SizedBox(height: 16),
          Text('Virtual disk: up to ${_size.round()} GB', style: const TextStyle(fontWeight: FontWeight.w500)),
          Slider(min: 4, max: 128, divisions: 31, value: _size, label: '${_size.round()} GB', onChanged: (v) => setState(() => _size = v)),
          Text(
            'The disk only takes the space its files use (about 400 MB to start), up to this size. '
            '${formatSize(widget.free)} is free now. Creating it downloads Ubuntu, so you need to be online.',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: p != null ? null : () => Navigator.pop(context, (_name.text, _suite, _size.round())),
          child: const Text('Create'),
        ),
      ],
    );
  }
}
