import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_pty/flutter_pty.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import '../core/os.dart';
import '../core/storage.dart';
import '../wm/wm.dart';

const _nene = TerminalTheme(
  cursor: Color(0xFFFF8FB1),
  selection: Color(0x66FF8FB1),
  foreground: Color(0xFFEDE6F2),
  background: Color(0xFF14111A),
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
);

const _paper = TerminalTheme(
  cursor: Color(0xFFD6336C),
  selection: Color(0x55D6336C),
  foreground: Color(0xFF2A2430),
  background: Color(0xFFFBF8FC),
  black: Color(0xFF2A2430),
  red: Color(0xFFD12F4E),
  green: Color(0xFF2F9E44),
  yellow: Color(0xFFB7791F),
  blue: Color(0xFF3B5BDB),
  magenta: Color(0xFFD6336C),
  cyan: Color(0xFF0C8599),
  white: Color(0xFFCED4DA),
  brightBlack: Color(0xFF868E96),
  brightRed: Color(0xFFE03131),
  brightGreen: Color(0xFF37B24D),
  brightYellow: Color(0xFFF08C00),
  brightBlue: Color(0xFF4C6EF5),
  brightMagenta: Color(0xFFE64980),
  brightCyan: Color(0xFF1098AD),
  brightWhite: Color(0xFF000000),
  searchHitBackground: Color(0xFFFFD43B),
  searchHitBackgroundCurrent: Color(0xFFD6336C),
  searchHitForeground: Color(0xFF000000),
);

final terminalThemes = <String, TerminalTheme>{
  'nene': _nene,
  'paper': _paper,
  'classic': TerminalThemes.defaultTheme,
  'mono': TerminalThemes.whiteOnBlack,
};

class _Session {
  _Session(this.title) : terminal = Terminal(maxLines: 10000);
  String title;
  final Terminal terminal;
  final controller = TerminalController();
  Pty? pty;
  bool exited = false;
}

class TerminalApp extends StatefulWidget {
  const TerminalApp({super.key, required this.window});
  final WinEntry window;

  @override
  State<TerminalApp> createState() => _TerminalAppState();
}

class _TerminalAppState extends State<TerminalApp> {
  final List<_Session> _tabs = [];
  int _current = 0;
  int _counter = 0;

  NeneOS get os => NeneOS.I;

  @override
  void initState() {
    super.initState();
    _newTab();
  }

  @override
  void dispose() {
    for (final s in _tabs) {
      s.pty?.kill();
    }
    super.dispose();
  }

  String _rcFile(String home) {
    final u = os.user;
    final name = u?.username ?? 'guest';
    final rc = File('$home/.nenerc');
    rc.writeAsStringSync('''
# NeneOS terminal profile (regenerated on every launch)
export HOME="$home"
export USER="$name"
export TERM=xterm-256color
export COLORTERM=truecolor
export HISTFILE="$home/.bash_history"
export PATH="\$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"
PS1='\\[\\e[38;5;211m\\]$name@${os.sys.deviceName}\\[\\e[0m\\]:\\[\\e[38;5;111m\\]\\w\\[\\e[0m\\]\\\$ '
alias ls='ls --color=auto'
alias ll='ls -lah --color=auto'
alias grep='grep --color=auto'
neofetch() {
  echo -e "\\e[38;5;211m   /\\\\_/\\\\   \\e[0m \\e[1m$name@${os.sys.deviceName}\\e[0m"
  echo -e "\\e[38;5;211m  ( o.o )  \\e[0m OS:      \$(. /etc/os-release 2>/dev/null; echo "\${PRETTY_NAME:-NeneOS}")"
  echo -e "\\e[38;5;211m   > ^ <   \\e[0m Kernel:  \$(uname -r)"
  echo -e "             Shell:   NeneOS Terminal (bash \${BASH_VERSION%%(*})"
  echo -e "             Uptime:  \$(cut -d. -f1 /proc/uptime | awk '{printf "%dh %dm", \$1/3600, (\$1%3600)/60}')"
  echo -e "             Memory:  \$(awk '/MemTotal/{t=\$2}/MemAvailable/{a=\$2}END{printf "%d MiB / %d MiB", (t-a)/1024, t/1024}' /proc/meminfo)"
}
[ -f "\$HOME/.bashrc" ] && . "\$HOME/.bashrc"
# root isn't reachable from here (the shell runs without privileges);
# say where it is instead of a bare "permission denied"
_nene_noroot() {
  echo -e "\\e[38;5;215m\$1:\\e[0m root isn't available in the NeneOS Terminal." >&2
  echo "  Install apps from the Store, or use Dev Containers (devcon) for a root shell with its own apt." >&2
  echo "  Administrators: Settings › Advanced › Advanced Terminal (recorded, after a backup)." >&2
  return 1
}
for _c in sudo su pkexec doas run0 sudoedit; do eval "\$_c() { _nene_noroot \$_c; }"; done; unset _c
echo -e "\\e[38;5;211mWelcome to NeneOS Terminal\\e[0m — type \\e[1mneofetch\\e[0m to say hi."
''');
    return rc.path;
  }

  void _newTab() {
    final s = _Session('Shell ${++_counter}');
    setState(() {
      _tabs.add(s);
      _current = _tabs.length - 1;
    });
    WidgetsBinding.instance.endOfFrame.then((_) {
      if (mounted) _start(s);
    });
  }

  /// The first tab starts in the folder the window was opened for
  /// (Files › Open in Terminal); later tabs start in the home folder.
  String _startDir(String home) {
    final cwd = widget.window.args?['cwd'] as String?;
    if (cwd != null && !_usedCwd && Directory(cwd).existsSync()) {
      _usedCwd = true;
      return cwd;
    }
    return home;
  }

  bool _usedCwd = false;

  bool _usedCommand = false;

  void _start(_Session s) {
    final home = Storage.userHome(os.user?.username ?? 'guest').path;
    var shell = File('/bin/bash').existsSync() ? '/bin/bash' : '/bin/sh';
    var args = shell.endsWith('bash') ? ['--rcfile', _rcFile(home), '-i'] : ['-i'];
    // the first tab can run a given program instead (Dev Containers › Open)
    final command = widget.window.args?['command'];
    if (command is List && command.isNotEmpty && !_usedCommand) {
      _usedCommand = true;
      shell = '${command.first}';
      args = [for (final a in command.skip(1)) '$a'];
      final t = widget.window.args?['title'];
      if (t is String) {
        s.title = t;
        widget.window.title = 'Terminal — $t';
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() {});
          os.wm.touch();
        });
      }
    }
    try {
      final env = Map<String, String>.from(Platform.environment)
        ..['HOME'] = home
        ..['TERM'] = 'xterm-256color';
      // X programs only while Linux apps are on: otherwise nothing frames
      // their windows and they would keep the keyboard
      if (!os.x11.enabled) env.remove('DISPLAY');
      final pty = Pty.start(
        shell,
        arguments: args,
        workingDirectory: _startDir(home),
        environment: env,
        columns: s.terminal.viewWidth,
        rows: s.terminal.viewHeight,
      );
      s.pty = pty;
      pty.output.cast<List<int>>().transform(const Utf8Decoder(allowMalformed: true)).listen(s.terminal.write);
      pty.exitCode.then((code) {
        s.exited = true;
        s.terminal.write('\r\n\x1b[2m[process exited with code $code]\x1b[0m\r\n');
        if (mounted) {
          final i = _tabs.indexOf(s);
          if (i >= 0) _closeTab(i);
        }
      });
      s.terminal.onOutput = (data) => pty.write(const Utf8Encoder().convert(data));
      s.terminal.onResize = (w, h, pw, ph) => pty.resize(h, w);
      s.terminal.onTitleChange = (t) {
        if (!mounted) return;
        setState(() => s.title = t);
        if (_tabs[_current] == s) {
          widget.window.title = 'Terminal — $t';
          os.wm.touch();
        }
      };
    } catch (e) {
      s.terminal.write('Failed to start $shell: $e\r\n');
    }
  }

  void _closeTab(int i) {
    final s = _tabs[i];
    if (!s.exited) s.pty?.kill();
    if (_tabs.length == 1) {
      os.wm.close(widget.window);
      return;
    }
    setState(() {
      _tabs.removeAt(i);
      _current = _current.clamp(0, _tabs.length - 1);
    });
  }

  Future<void> _copy(_Session s) async {
    final sel = s.controller.selection;
    if (sel == null) return;
    await Clipboard.setData(ClipboardData(text: s.terminal.buffer.getText(sel)));
    s.controller.clearSelection();
  }

  Future<void> _paste(_Session s) async {
    final data = await Clipboard.getData('text/plain');
    if (data?.text != null) s.terminal.paste(data!.text!);
  }

  @override
  Widget build(BuildContext context) {
    final p = os.prefs;
    final theme = terminalThemes[p.terminalTheme] ?? _nene;
    final scheme = Theme.of(context).colorScheme;
    final s = _tabs.isEmpty ? null : _tabs[_current];
    return Container(
      color: theme.background,
      child: Column(
        children: [
          Container(
            height: 34,
            color: Color.lerp(theme.background, scheme.onSurface, 0.05),
            child: Row(
              children: [
                Expanded(
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (final (i, t) in _tabs.indexed)
                        GestureDetector(
                          onTap: () => setState(() => _current = i),
                          onTertiaryTapUp: (_) => _closeTab(i),
                          child: Container(
                            padding: const EdgeInsets.only(left: 12, right: 4),
                            margin: const EdgeInsets.only(top: 4, left: 4),
                            decoration: BoxDecoration(
                              color: i == _current ? theme.background : Colors.transparent,
                              borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
                            ),
                            child: Row(children: [
                              Icon(Icons.terminal, size: 14, color: theme.foreground.withValues(alpha: 0.7)),
                              const SizedBox(width: 6),
                              ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 160),
                                child: Text(t.title,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 12, color: theme.foreground.withValues(alpha: i == _current ? 1 : 0.6))),
                              ),
                              IconButton(
                                iconSize: 14,
                                visualDensity: VisualDensity.compact,
                                onPressed: () => _closeTab(i),
                                icon: Icon(Icons.close, color: theme.foreground.withValues(alpha: 0.6)),
                              ),
                            ]),
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'New tab',
                  iconSize: 18,
                  onPressed: _newTab,
                  icon: Icon(Icons.add, color: theme.foreground),
                ),
                PopupMenuButton<String>(
                  tooltip: 'Options',
                  icon: Icon(Icons.more_vert, size: 18, color: theme.foreground),
                  onSelected: (v) {
                    if (v.startsWith('theme:')) os.updatePrefs((p) => p.terminalTheme = v.substring(6));
                    if (v == 'bigger') os.updatePrefs((p) => p.terminalFontSize = (p.terminalFontSize + 1).clamp(9, 28));
                    if (v == 'smaller') os.updatePrefs((p) => p.terminalFontSize = (p.terminalFontSize - 1).clamp(9, 28));
                    if (v == 'copy' && s != null) _copy(s);
                    if (v == 'paste' && s != null) _paste(s);
                    if (v == 'clear' && s != null) s.terminal.write('\x1b[2J\x1b[H');
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'copy', child: Text('Copy  (Ctrl+Shift+C)')),
                    const PopupMenuItem(value: 'paste', child: Text('Paste (Ctrl+Shift+V)')),
                    const PopupMenuItem(value: 'clear', child: Text('Clear screen')),
                    const PopupMenuDivider(),
                    const PopupMenuItem(value: 'bigger', child: Text('Larger text')),
                    const PopupMenuItem(value: 'smaller', child: Text('Smaller text')),
                    const PopupMenuDivider(),
                    for (final t in terminalThemes.keys)
                      CheckedPopupMenuItem(value: 'theme:$t', checked: p.terminalTheme == t, child: Text('Theme: $t')),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: s == null
                ? const SizedBox()
                : CallbackShortcuts(
                    bindings: {
                      const SingleActivator(LogicalKeyboardKey.keyC, control: true, shift: true): () => _copy(s),
                      const SingleActivator(LogicalKeyboardKey.keyV, control: true, shift: true): () => _paste(s),
                      const SingleActivator(LogicalKeyboardKey.keyT, control: true, shift: true): _newTab,
                      const SingleActivator(LogicalKeyboardKey.keyW, control: true, shift: true): () => _closeTab(_current),
                    },
                    child: IndexedStack(
                      index: _current,
                      children: [
                        for (final t in _tabs)
                          TerminalView(
                            t.terminal,
                            key: ObjectKey(t),
                            controller: t.controller,
                            // keys straight from the keyboard: the IME path re-sends the whole
                            // buffer when the next key beats its asynchronous reset ("f","fr","fro"…)
                            hardwareKeyboardOnly: true,
                            autofocus: true,
                            theme: theme,
                            padding: const EdgeInsets.all(6),
                            cursorType: TerminalCursorType.block,
                            alwaysShowCursor: !p.terminalCursorBlink,
                            textStyle: TerminalStyle(fontSize: p.terminalFontSize),
                            onSecondaryTapDown: (details, offset) async {
                              if (t.controller.selection != null) {
                                await _copy(t);
                              } else {
                                await _paste(t);
                              }
                            },
                          ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
