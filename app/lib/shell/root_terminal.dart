import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_pty/flutter_pty.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

/// Advanced Terminal: the whole screen of a one-time root boot
/// (nene-rootterm.service). A root shell, recorded with script(1) (input,
/// output and timing) in /var/log/nene/root-terminal, the name of the
/// administrator who asked for it, and a power button.
bool get isRootTerminalBoot => Platform.environment['NENE_ROOT_TERMINAL'] == '1';

const _logDir = '/var/log/nene/root-terminal';

class RootTerminalApp extends StatelessWidget {
  const RootTerminalApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'NeneOS Advanced Terminal',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFFF8FB1), brightness: Brightness.dark),
        fontFamily: 'Ubuntu',
      ),
      home: const RootTerminalScreen(),
    );
  }
}

class RootTerminalScreen extends StatefulWidget {
  const RootTerminalScreen({super.key});

  @override
  State<RootTerminalScreen> createState() => _RootTerminalScreenState();
}

class _RootTerminalScreenState extends State<RootTerminalScreen> {
  final terminal = Terminal(maxLines: 20000);
  final controller = TerminalController();
  Pty? _pty;
  Map<String, dynamic> _req = const {};
  String _record = '';
  int _shells = 0;
  DateTime _now = DateTime.now();
  Timer? _clock;

  String get _user => '${_req['user'] ?? '?'}';
  String get _name => '${_req['name'] ?? _user}';

  @override
  void initState() {
    super.initState();
    try {
      _req = jsonDecode(File('/run/nene/root-terminal.json').readAsStringSync()) as Map<String, dynamic>;
    } catch (_) {}
    _clock = Timer.periodic(const Duration(seconds: 15), (_) => setState(() => _now = DateTime.now()));
    WidgetsBinding.instance.endOfFrame.then((_) => _start());
  }

  @override
  void dispose() {
    _clock?.cancel();
    _pty?.kill();
    super.dispose();
  }

  void _audit(String msg) {
    try {
      Directory(_logDir).createSync(recursive: true);
      final t = DateTime.now().toIso8601String().replaceFirst('T', ' ').split('.').first;
      File('$_logDir/audit.log').writeAsStringSync('$t $msg\n', mode: FileMode.append, flush: true);
    } catch (_) {}
  }

  String _stamp() {
    final n = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${n.year}${two(n.month)}${two(n.day)}-${two(n.hour)}${two(n.minute)}${two(n.second)}';
  }

  void _start() {
    _shells++;
    Directory(_logDir).createSync(recursive: true);
    final base = '$_logDir/${_stamp()}-$_user';
    _record = '$base.log';
    _audit('shell $_shells started for $_user ($_name), recording $base.{log,timing}');
    final rc = File('/run/nene/rootterm.bashrc');
    rc.writeAsStringSync('''
[ -f /etc/bash.bashrc ] && . /etc/bash.bashrc
[ -f /root/.bashrc ] && . /root/.bashrc
export NENE_ROOT_TERMINAL_BY="$_user"
PS1='\\[\\e[1;38;5;203m\\]root\\[\\e[0m\\]@\\h (\\[\\e[38;5;215m\\]for $_user\\[\\e[0m\\]):\\[\\e[38;5;111m\\]\\w\\[\\e[0m\\]# '
''');
    if (_shells == 1) {
      terminal.write('\x1b[1;38;5;215mNeneOS Advanced Terminal\x1b[0m — a root shell, opened by '
          '\x1b[1m$_name\x1b[0m ($_user).\r\n'
          '\x1b[2mEverything typed and shown here is recorded in $_logDir.\r\n'
          '${_req['backup'] != null ? 'System backup taken before this session: ${_req['backup']} (restore it from NeneOS Recovery).\r\n' : 'No system backup was taken before this session.\r\n'}'
          'Use the power button (bottom right) to go back to the desktop.\x1b[0m\r\n\r\n');
    }
    final env = Map<String, String>.from(Platform.environment)
      ..['HOME'] = '/root'
      ..['USER'] = 'root'
      ..['LOGNAME'] = 'root'
      ..['TERM'] = 'xterm-256color'
      ..['SHELL'] = '/bin/bash'
      ..remove('NENE_ROOT_TERMINAL');
    // script(1): -B records input and output, -T the timing (scriptreplay)
    final pty = Pty.start(
      '/usr/bin/script',
      arguments: ['-q', '-f', '-B', _record, '-T', '$base.timing', '-c', '/bin/bash --rcfile ${rc.path} -i'],
      workingDirectory: '/root',
      environment: env,
      columns: terminal.viewWidth,
      rows: terminal.viewHeight,
    );
    _pty = pty;
    pty.output.cast<List<int>>().transform(const Utf8Decoder(allowMalformed: true)).listen(terminal.write);
    pty.exitCode.then((code) {
      _audit('shell $_shells ended (exit $code)');
      if (!mounted) return;
      terminal.write('\r\n\x1b[2m[the shell ended; a new recorded shell starts]\x1b[0m\r\n\r\n');
      _start();
    });
    terminal.onOutput = (data) => pty.write(const Utf8Encoder().convert(data));
    terminal.onResize = (w, h, _, _) => pty.resize(h, w);
    setState(() {});
  }

  Future<void> _power() async {
    final r = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.power_settings_new),
        title: const Text('Leave Advanced Terminal?'),
        content: const SizedBox(
          width: 380,
          child: Text('The root shell ends. NeneOS starts normally, with the desktop.'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          OutlinedButton(onPressed: () => Navigator.pop(c, 'poweroff'), child: const Text('Shut down')),
          FilledButton(onPressed: () => Navigator.pop(c, 'reboot'), child: const Text('Restart to the desktop')),
        ],
      ),
    );
    if (r == null) return;
    _audit('$r requested from Advanced Terminal');
    _pty?.kill();
    await Process.run('sync', []);
    await Process.run('systemctl', [r]);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    String two(int v) => v.toString().padLeft(2, '0');
    return Scaffold(
      backgroundColor: const Color(0xFF0D0B14),
      body: Column(children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
            child: TerminalView(
              terminal,
              controller: controller,
              autofocus: true,
              // keys straight from the keyboard: the IME path re-sends the whole
              // buffer when the next key beats its asynchronous reset ("f","fr","fro"…)
              hardwareKeyboardOnly: true,
              padding: const EdgeInsets.all(8),
              cursorType: TerminalCursorType.block,
              textStyle: const TerminalStyle(fontSize: 15),
              theme: const TerminalTheme(
                cursor: Color(0xFFFF6B6B),
                selection: Color(0x66FF8FB1),
                foreground: Color(0xFFEDE6F2),
                background: Color(0xFF0D0B14),
                black: Color(0xFF1E1A24),
                red: Color(0xFFFF6B81),
                green: Color(0xFF7BE495),
                yellow: Color(0xFFFFD580),
                blue: Color(0xFF7AA2FF),
                magenta: Color(0xFFFF8FB1),
                cyan: Color(0xFF5CD6E8),
                white: Color(0xFFD8D0DE),
                brightBlack: Color(0xFF6B6275),
                brightRed: Color(0xFFFF8FA0),
                brightGreen: Color(0xFFA6F0B5),
                brightYellow: Color(0xFFFFE3A8),
                brightBlue: Color(0xFFA5C0FF),
                brightMagenta: Color(0xFFFFB3CB),
                brightCyan: Color(0xFF8DE6F2),
                brightWhite: Color(0xFFFFFFFF),
                searchHitBackground: Color(0xFFFFD580),
                searchHitBackgroundCurrent: Color(0xFFFF8FB1),
                searchHitForeground: Color(0xFF14111A),
              ),
              onSecondaryTapDown: (_, _) async {
                final sel = controller.selection;
                if (sel != null) {
                  await Clipboard.setData(ClipboardData(text: terminal.buffer.getText(sel)));
                  controller.clearSelection();
                } else {
                  final d = await Clipboard.getData('text/plain');
                  if (d?.text != null) terminal.paste(d!.text!);
                }
              },
            ),
          ),
        ),
        // the bar: what this is, who opened it, the power button
        Container(
          height: 52,
          margin: const EdgeInsets.all(10),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: const Color(0xFF1C1724),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFF3A2F48)),
          ),
          child: Row(children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(color: const Color(0xFFFF6B6B), borderRadius: BorderRadius.circular(8)),
              child: const Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.admin_panel_settings, size: 16, color: Color(0xFF1C1724)),
                SizedBox(width: 6),
                Text('ROOT', style: TextStyle(color: Color(0xFF1C1724), fontWeight: FontWeight.w800, letterSpacing: 1)),
              ]),
            ),
            const SizedBox(width: 12),
            const Text('Advanced Terminal', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
            const SizedBox(width: 18),
            Icon(Icons.person_outline, size: 18, color: scheme.onSurfaceVariant),
            const SizedBox(width: 6),
            Flexible(
              child: Text('Opened by $_name ($_user)',
                  overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurface)),
            ),
            const SizedBox(width: 18),
            const Icon(Icons.fiber_manual_record, size: 12, color: Color(0xFFFF6B6B)),
            const SizedBox(width: 6),
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: Tooltip(
                  message: _record,
                  child: Text('Recorded', overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant)),
                ),
              ),
            ),
            Text('${two(_now.hour)}:${two(_now.minute)}', style: TextStyle(color: scheme.onSurface, fontSize: 15)),
            const SizedBox(width: 12),
            Tooltip(
              message: 'Restart or shut down',
              child: IconButton.filledTonal(
                onPressed: _power,
                icon: const Icon(Icons.power_settings_new),
              ),
            ),
          ]),
        ),
      ]),
    );
  }
}
