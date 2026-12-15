import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/os.dart';
import '../core/system_info.dart';
import '../wm/wm.dart';

/// One process, from /proc.
class ProcInfo {
  ProcInfo(this.pid);
  final int pid;
  String name = '';
  String command = '';
  int uid = -1;
  int ppid = 0;
  int rssKb = 0;
  int threads = 1;
  String state = '';
  int ticks = 0; // utime + stime
  double cpu = 0; // % of the whole machine

  String get user => switch (uid) {
        0 => 'root',
        _ when uid == TaskSampler.myUid => Platform.environment['USER'] ?? 'you',
        _ => '$uid',
      };
}

/// Samples /proc every [period]: per-process CPU from the change in their
/// ticks against the machine's total, memory and CPU history for the graphs.
class TaskSampler extends ChangeNotifier {
  TaskSampler() {
    _sample();
    _timer = Timer.periodic(period, (_) => _sample());
  }

  static const period = Duration(seconds: 2);
  static const history = 60;
  static final int myUid = _ownUid();
  static int _ownUid() {
    try {
      for (final l in File('/proc/self/status').readAsLinesSync()) {
        if (l.startsWith('Uid:')) return int.parse(l.split(RegExp(r'\s+'))[1]);
      }
    } catch (_) {}
    return -1;
  }

  Timer? _timer;
  Map<int, ProcInfo> procs = {};
  final Map<int, int> _lastTicks = {};
  int _lastTotal = 0, _lastIdle = 0;
  double cpu = 0;
  List<double> perCore = [];
  List<int> _lastCoreTotal = [], _lastCoreIdle = [];
  final List<double> cpuHistory = [];
  final List<double> memHistory = [];
  int memTotalMb = 0, memUsedMb = 0, swapTotalMb = 0, swapUsedMb = 0;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  static String _read(String p) {
    try {
      return File(p).readAsStringSync();
    } catch (_) {
      return '';
    }
  }

  void _sample() {
    // machine CPU
    var totalDelta = 0;
    final cores = <double>[];
    final coreTotal = <int>[], coreIdle = <int>[];
    for (final l in _read('/proc/stat').split('\n')) {
      if (!l.startsWith('cpu')) continue;
      final f = l.split(RegExp(r'\s+'));
      final v = f.skip(1).where((s) => s.isNotEmpty).map(int.parse).toList();
      if (v.length < 4) continue;
      final total = v.take(8).fold<int>(0, (a, b) => a + b);
      final idle = v[3] + (v.length > 4 ? v[4] : 0);
      if (f[0] == 'cpu') {
        totalDelta = total - _lastTotal;
        final idleDelta = idle - _lastIdle;
        if (_lastTotal > 0 && totalDelta > 0) cpu = (100 * (1 - idleDelta / totalDelta)).clamp(0, 100).toDouble();
        _lastTotal = total;
        _lastIdle = idle;
      } else {
        final i = coreTotal.length;
        coreTotal.add(total);
        coreIdle.add(idle);
        if (i < _lastCoreTotal.length && total > _lastCoreTotal[i]) {
          cores.add((100 * (1 - (idle - _lastCoreIdle[i]) / (total - _lastCoreTotal[i]))).clamp(0, 100).toDouble());
        } else {
          cores.add(0);
        }
      }
    }
    _lastCoreTotal = coreTotal;
    _lastCoreIdle = coreIdle;
    perCore = cores;

    // memory
    int kb(String key) {
      final m = RegExp('^$key:\\s+(\\d+)', multiLine: true).firstMatch(_read('/proc/meminfo'));
      return int.tryParse(m?.group(1) ?? '') ?? 0;
    }

    memTotalMb = kb('MemTotal') ~/ 1024;
    memUsedMb = memTotalMb - kb('MemAvailable') ~/ 1024;
    swapTotalMb = kb('SwapTotal') ~/ 1024;
    swapUsedMb = swapTotalMb - kb('SwapFree') ~/ 1024;
    void push(List<double> h, double v) {
      h.add(v);
      if (h.length > history) h.removeAt(0);
    }

    push(cpuHistory, cpu);
    push(memHistory, memTotalMb == 0 ? 0 : 100 * memUsedMb / memTotalMb);

    // processes
    final now = <int, ProcInfo>{};
    try {
      for (final e in Directory('/proc').listSync(followLinks: false)) {
        final pid = int.tryParse(e.path.substring(6));
        if (pid == null) continue;
        final stat = _read('/proc/$pid/stat');
        final close = stat.lastIndexOf(')');
        if (close < 0) continue;
        final p = ProcInfo(pid)..name = stat.substring(stat.indexOf('(') + 1, close);
        final f = stat.substring(close + 2).split(' ');
        // fields after the name: state ppid ... utime(14) stime(15) ... threads(20)
        if (f.length > 18) {
          p.state = f[0];
          p.ppid = int.tryParse(f[1]) ?? 0;
          p.ticks = (int.tryParse(f[11]) ?? 0) + (int.tryParse(f[12]) ?? 0);
          p.threads = int.tryParse(f[17]) ?? 1;
        }
        for (final l in _read('/proc/$pid/status').split('\n')) {
          if (l.startsWith('Uid:')) p.uid = int.tryParse(l.split(RegExp(r'\s+'))[1]) ?? -1;
          if (l.startsWith('VmRSS:')) p.rssKb = int.tryParse(RegExp(r'\d+').stringMatch(l) ?? '') ?? 0;
        }
        p.command = _read('/proc/$pid/cmdline').replaceAll('\x00', ' ').trim();
        final last = _lastTicks[pid];
        if (last != null && totalDelta > 0) {
          // /proc/stat's total counts every core: this is % of the machine
          p.cpu = (100 * (p.ticks - last) / totalDelta).clamp(0, 100).toDouble();
        }
        now[pid] = p;
      }
    } catch (_) {}
    _lastTicks
      ..clear()
      ..addEntries(now.values.map((p) => MapEntry(p.pid, p.ticks)));
    procs = now;
    notifyListeners();
  }

  /// End (TERM) or kill (KILL) a process of our own user. Root's, and the
  /// shell itself, are refused.
  static String? end(ProcInfo p, {bool force = false}) {
    if (p.pid == pid) return 'This is NeneOS itself.';
    if (p.uid != myUid) return 'Only your own programs can be ended.';
    final ok = Process.killPid(p.pid, force ? ProcessSignal.sigkill : ProcessSignal.sigterm);
    return ok ? null : 'It could not be ended.';
  }
}

String fmtMb(num mb) => mb >= 1024 ? '${(mb / 1024).toStringAsFixed(1)} GB' : '${mb.round()} MB';

class TaskManagerApp extends StatefulWidget {
  const TaskManagerApp({super.key, required this.window});
  final WinEntry window;

  @override
  State<TaskManagerApp> createState() => _TaskManagerAppState();
}

class _TaskManagerAppState extends State<TaskManagerApp> {
  final s = TaskSampler();
  int tab = 0;
  String filter = '';
  String sort = 'cpu';
  bool desc = true;
  bool mineOnly = false;
  int? selected;

  @override
  void dispose() {
    s.dispose();
    super.dispose();
  }

  void _toast(String msg) => ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(msg)));

  Future<void> _end(ProcInfo p, {bool force = false}) async {
    if (force) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('Kill “${p.name}”?'),
          content: const Text('It stops at once, without saving anything.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Kill')),
          ],
        ),
      );
      if (ok != true) return;
    }
    final err = TaskSampler.end(p, force: force);
    if (err != null) _toast(err);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      child: ListenableBuilder(
        listenable: Listenable.merge([s, NeneOS.I.wm]),
        builder: (context, _) => Row(children: [
          // side rail
          Container(
            width: 190,
            color: scheme.surfaceContainerLow,
            padding: const EdgeInsets.fromLTRB(10, 14, 10, 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final (i, icon, label) in [
                (0, Icons.web_asset, 'Apps'),
                (1, Icons.list_alt, 'Processes'),
                (2, Icons.monitor_heart_outlined, 'Performance'),
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: ListTile(
                    dense: true,
                    selected: tab == i,
                    selectedTileColor: scheme.secondaryContainer,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    leading: Icon(icon, size: 20),
                    title: Text(label),
                    onTap: () => setState(() => tab = i),
                  ),
                ),
              const Spacer(),
              _mini(scheme, 'CPU', '${s.cpu.round()} %', s.cpu / 100),
              const SizedBox(height: 10),
              _mini(scheme, 'Memory', '${fmtMb(s.memUsedMb)} / ${fmtMb(s.memTotalMb)}',
                  s.memTotalMb == 0 ? 0 : s.memUsedMb / s.memTotalMb),
            ]),
          ),
          Expanded(
            child: switch (tab) {
              0 => _apps(scheme),
              1 => _processes(scheme),
              _ => _performance(scheme),
            },
          ),
        ]),
      ),
    );
  }

  Widget _mini(ColorScheme scheme, String label, String value, double frac) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12)),
      Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
      const SizedBox(height: 4),
      LinearProgressIndicator(value: frac.clamp(0, 1), minHeight: 5, borderRadius: BorderRadius.circular(3)),
    ]);
  }

  // ---- Apps: the windows that are open ----
  Widget _apps(ColorScheme scheme) {
    final os = NeneOS.I;
    final wins = os.wm.windows.where((w) => !w.closing && w.id != widget.window.id).toList().reversed.toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _header('Apps', '${wins.length} open'),
      Expanded(
        child: wins.isEmpty
            ? Center(child: Text('No other apps are open.', style: TextStyle(color: scheme.onSurfaceVariant)))
            : ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                itemCount: wins.length,
                separatorBuilder: (_, _) => const SizedBox(height: 6),
                itemBuilder: (_, i) {
                  final w = wins[i];
                  final def = w.isX11 ? null : os.apps.get(w.appId);
                  final kind = w.isAndroid
                      ? 'Android app'
                      : w.isX11
                          ? 'Linux app'
                          : 'NeneOS app';
                  return Card(
                    margin: EdgeInsets.zero,
                    elevation: 0,
                    color: scheme.surfaceContainer,
                    child: ListTile(
                      leading: CircleAvatar(
                        backgroundColor: def?.color ?? scheme.tertiaryContainer,
                        child: Icon(def?.icon ?? (w.isAndroid ? Icons.android : Icons.desktop_windows_outlined),
                            color: Colors.white, size: 20),
                      ),
                      title: Text(w.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text('$kind${w.minimized ? ' · minimized' : ''}'),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        TextButton(
                          onPressed: () {
                            if (w.minimized) w.minimized = false;
                            os.wm.focus(w);
                          },
                          child: const Text('Switch to'),
                        ),
                        const SizedBox(width: 6),
                        FilledButton.tonal(
                          onPressed: () {
                            if (w.isX11) {
                              // ask nicely first; Kill from Processes if it hangs
                              os.wm.close(w);
                            } else {
                              os.wm.close(w);
                            }
                          },
                          child: const Text('End task'),
                        ),
                        if (w.isX11) ...[
                          const SizedBox(width: 6),
                          IconButton(
                            tooltip: 'Force close',
                            onPressed: () => os.x11.kill(w),
                            icon: const Icon(Icons.dangerous_outlined),
                          ),
                        ],
                      ]),
                    ),
                  );
                },
              ),
      ),
    ]);
  }

  Widget _header(String title, String sub, {List<Widget> actions = const []}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 16, 12),
      child: Row(children: [
        Text(title, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(width: 12),
        Text(sub, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        const Spacer(),
        ...actions,
      ]),
    );
  }

  // ---- Processes ----
  Widget _processes(ColorScheme scheme) {
    var list = s.procs.values.where((p) => p.ppid != 2 && p.pid != 2).toList(); // no kernel threads
    if (mineOnly) list = list.where((p) => p.uid == TaskSampler.myUid).toList();
    if (filter.isNotEmpty) {
      final f = filter.toLowerCase();
      list = list.where((p) => p.name.toLowerCase().contains(f) || p.command.toLowerCase().contains(f) || '${p.pid}' == f).toList();
    }
    int cmp(ProcInfo a, ProcInfo b) => switch (sort) {
          'name' => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
          'pid' => a.pid.compareTo(b.pid),
          'mem' => a.rssKb.compareTo(b.rssKb),
          'user' => a.user.compareTo(b.user),
          _ => a.cpu.compareTo(b.cpu) != 0 ? a.cpu.compareTo(b.cpu) : a.rssKb.compareTo(b.rssKb),
        };
    list.sort((a, b) => desc ? cmp(b, a) : cmp(a, b));
    final sel = selected == null ? null : s.procs[selected];

    Widget col(String key, String label, {int flex = 1, bool right = false}) => Expanded(
          flex: flex,
          child: InkWell(
            onTap: () => setState(() {
              if (sort == key) {
                desc = !desc;
              } else {
                sort = key;
                desc = key == 'cpu' || key == 'mem';
              }
            }),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
              child: Row(mainAxisAlignment: right ? MainAxisAlignment.end : MainAxisAlignment.start, children: [
                Text(label, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5)),
                if (sort == key) Icon(desc ? Icons.arrow_drop_down : Icons.arrow_drop_up, size: 18),
              ]),
            ),
          ),
        );

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _header('Processes', '${list.length} shown', actions: [
        SizedBox(
          width: 220,
          height: 38,
          child: TextField(
            decoration: const InputDecoration(
              isDense: true,
              prefixIcon: Icon(Icons.search, size: 18),
              hintText: 'Filter',
              border: OutlineInputBorder(),
            ),
            onChanged: (v) => setState(() => filter = v.trim()),
          ),
        ),
        const SizedBox(width: 10),
        FilterChip(label: const Text('Only mine'), selected: mineOnly, onSelected: (v) => setState(() => mineOnly = v)),
      ]),
      Container(
        margin: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
        ),
        child: Row(children: [
          col('name', 'Name', flex: 4),
          col('pid', 'PID', right: true),
          col('user', 'User', flex: 1),
          col('cpu', 'CPU', right: true),
          col('mem', 'Memory', flex: 2, right: true),
        ]),
      ),
      Expanded(
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 16),
          color: scheme.surfaceContainerLowest,
          child: ListView.builder(
            itemExtent: 34,
            itemCount: list.length,
            itemBuilder: (_, i) {
              final p = list[i];
              final mine = p.uid == TaskSampler.myUid;
              return Material(
                color: selected == p.pid ? scheme.secondaryContainer : Colors.transparent,
                child: InkWell(
                  onTap: () => setState(() => selected = p.pid),
                  onDoubleTap: () => setState(() => selected = p.pid),
                  child: Tooltip(
                    message: p.command.isEmpty ? p.name : p.command,
                    waitDuration: const Duration(milliseconds: 700),
                    child: Row(children: [
                      Expanded(
                        flex: 4,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: Row(children: [
                            Icon(mine ? Icons.memory : Icons.lock_outline, size: 15, color: scheme.onSurfaceVariant),
                            const SizedBox(width: 8),
                            Expanded(child: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
                          ]),
                        ),
                      ),
                      Expanded(child: Text('${p.pid}', textAlign: TextAlign.right, style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]))),
                      Expanded(child: Padding(padding: const EdgeInsets.only(left: 12), child: Text(p.user, maxLines: 1, overflow: TextOverflow.ellipsis))),
                      Expanded(
                        child: Text(p.cpu < 0.05 ? '0 %' : '${p.cpu.toStringAsFixed(1)} %',
                            textAlign: TextAlign.right, style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
                      ),
                      Expanded(
                        flex: 2,
                        child: Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: Text(fmtMb(p.rssKb / 1024),
                              textAlign: TextAlign.right, style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
                        ),
                      ),
                    ]),
                  ),
                ),
              );
            },
          ),
        ),
      ),
      // details + actions of the selected process
      Container(
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 14),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh,
          borderRadius: const BorderRadius.vertical(bottom: Radius.circular(10)),
        ),
        child: Row(children: [
          Expanded(
            child: Text(
              sel == null
                  ? 'Select a process. Only your own programs can be ended; system ones are locked.'
                  : '${sel.name} · PID ${sel.pid} · ${sel.threads} threads · ${sel.user}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ),
          TextButton(
            onPressed: sel == null || sel.uid != TaskSampler.myUid || sel.pid == pid ? null : () => _end(sel, force: true),
            child: const Text('Kill'),
          ),
          const SizedBox(width: 6),
          FilledButton.tonal(
            onPressed: sel == null || sel.uid != TaskSampler.myUid || sel.pid == pid ? null : () => _end(sel),
            child: const Text('End process'),
          ),
        ]),
      ),
    ]);
  }

  // ---- Performance ----
  Widget _performance(ColorScheme scheme) {
    final up = SystemInfo.uptime;
    return ListView(padding: const EdgeInsets.fromLTRB(0, 0, 0, 16), children: [
      _header('Performance', SystemInfo.cpuModel),
      _graphCard(scheme, 'CPU', '${s.cpu.round()} %', s.cpuHistory, scheme.primary, [
        ('Cores', '${s.perCore.length}'),
        ('Processes', '${s.procs.values.where((p) => p.pid != 2 && p.ppid != 2).length}'),
        ('Threads', '${s.procs.values.where((p) => p.pid != 2 && p.ppid != 2).fold<int>(0, (a, p) => a + p.threads)}'),
        ('Kernel threads', '${s.procs.values.where((p) => p.pid == 2 || p.ppid == 2).length}'),
        ('Up time', SystemInfo.formatDuration(up)),
      ], cores: s.perCore),
      _graphCard(scheme, 'Memory', '${fmtMb(s.memUsedMb)} of ${fmtMb(s.memTotalMb)}', s.memHistory, scheme.tertiary, [
        ('In use', fmtMb(s.memUsedMb)),
        ('Available', fmtMb(s.memTotalMb - s.memUsedMb)),
        if (s.swapTotalMb > 0) ('Swap', '${fmtMb(s.swapUsedMb)} of ${fmtMb(s.swapTotalMb)}'),
      ]),
    ]);
  }

  Widget _graphCard(ColorScheme scheme, String title, String value, List<double> hist, Color color,
      List<(String, String)> facts, {List<double> cores = const []}) {
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      elevation: 0,
      color: scheme.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const Spacer(),
            Text(value, style: TextStyle(color: color, fontWeight: FontWeight.w600)),
          ]),
          const SizedBox(height: 10),
          SizedBox(
            height: 120,
            child: CustomPaint(
              painter: _GraphPainter(hist, color, scheme.outlineVariant),
              size: Size.infinite,
            ),
          ),
          if (cores.length > 1) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final (i, c) in cores.indexed)
                Tooltip(
                  message: 'Core $i: ${c.round()} %',
                  child: Container(
                    width: 38,
                    height: 22,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: Color.lerp(scheme.surfaceContainerHighest, color, c / 100),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text('${c.round()}', style: const TextStyle(fontSize: 11)),
                  ),
                ),
            ]),
          ],
          const SizedBox(height: 10),
          Wrap(spacing: 28, runSpacing: 8, children: [
            for (final (k, v) in facts)
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(k, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                Text(v, style: const TextStyle(fontSize: 15)),
              ]),
          ]),
        ]),
      ),
    );
  }
}

class _GraphPainter extends CustomPainter {
  _GraphPainter(this.values, this.color, this.grid);
  final List<double> values;
  final Color color, grid;

  @override
  void paint(Canvas canvas, Size size) {
    final g = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final y = size.height * i / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), g);
    }
    if (values.length < 2) return;
    final n = TaskSampler.history - 1;
    final dx = size.width / n;
    final start = n - (values.length - 1);
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = (start + i) * dx;
      final y = size.height * (1 - math.min(values[i], 100) / 100);
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    final fill = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(start * dx, size.height)
      ..close();
    canvas.drawPath(fill, Paint()..color = color.withValues(alpha: 0.18));
    canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(_GraphPainter old) => true;
}
