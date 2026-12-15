import 'package:material_ui/material_ui.dart';

import '../../core/admin.dart';
import '../../core/os.dart';
import '../../core/accounts.dart';
import '../../core/installer.dart' show InstallerService;
import 'common.dart';

/// Settings › Advanced › Advanced Terminal: restart once into a root terminal
/// (no desktop), after a system backup. Administrators only; the password is
/// asked twice and checked by the root side.
class AdvancedTerminalGroup extends StatelessWidget {
  const AdvancedTerminalGroup({super.key});

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    final u = os.user;
    final admin = u != null && u.isAdmin && !u.isGuest;
    return SGroup(
      title: 'Advanced Terminal',
      subtitle: 'A root terminal for repairs, on its own start: no desktop, every session recorded.',
      children: [
        ListTile(
          leading: const Icon(Icons.admin_panel_settings_outlined),
          title: const Text('Advanced Terminal', style: TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text(admin
              ? 'Backs up the system, then restarts into a root terminal. Restart again to come back.'
              : 'Only an administrator can open it.'),
          enabled: admin,
          trailing: FilledButton.tonalIcon(
            onPressed: admin ? () => openAdvancedTerminal(context) : null,
            icon: const Icon(Icons.shield_outlined, size: 18),
            label: const Text('Open…'),
          ),
        ),
      ],
    );
  }
}

Future<void> openAdvancedTerminal(BuildContext context) async {
  final os = NeneOS.I;
  final u = os.user;
  if (u == null || !u.isAdmin || u.isGuest) return;
  if (!u.hasPassword) {
    await _info(context, 'Set a password first',
        'Advanced Terminal asks for your password. Create one in Settings › Accounts, then try again.');
    return;
  }
  final info = await AdminService.check(u.username);
  if (!context.mounted) return;
  if (info == null) {
    await _info(context, 'Advanced Terminal isn’t available', 'The administrator service isn’t answering.');
    return;
  }
  if (info['installed'] != true) {
    await _info(context, 'Install NeneOS first',
        'Advanced Terminal restarts the PC into a root terminal, which needs NeneOS installed on the disk (this is the USB session).');
    return;
  }
  if (info['enrolled'] != true) {
    await _info(context, 'Sign in again first',
        'NeneOS’s system service doesn’t know your administrator password yet. Sign out and back in with your password, then try again.\n\n'
        'If you were made an administrator after NeneOS was set up, another administrator has to have approved you: '
        'they do so by making you an administrator while signed in with their password. This keeps anyone who edits '
        'the account list from getting root.');
    return;
  }
  await showGeneralDialog<void>(
    context: context,
    barrierDismissible: false,
    barrierColor: Colors.black.withValues(alpha: 0.72),
    transitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (_, _, _) => _UacPrompt(user: u, info: info),
    transitionBuilder: (_, a, _, child) => FadeTransition(
      opacity: a,
      child: ScaleTransition(scale: Tween(begin: 0.96, end: 1.0).animate(a), child: child),
    ),
  );
}

Future<void> _info(BuildContext context, String title, String body) => showDialog(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.admin_panel_settings_outlined),
        title: Text(title),
        content: SizedBox(width: 380, child: Text(body)),
        actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
      ),
    );

enum _Stage { first, second, space, working, failed }

class _UacPrompt extends StatefulWidget {
  const _UacPrompt({required this.user, required this.info});
  final UserAccount user;
  final Map<String, dynamic> info;

  @override
  State<_UacPrompt> createState() => _UacPromptState();
}

class _UacPromptState extends State<_UacPrompt> {
  _Stage stage = _Stage.first;
  final _pw1 = TextEditingController(), _pw2 = TextEditingController();
  String? _error;
  double _pct = 0;
  String _status = '';
  bool _backup = true;

  int get _need => (widget.info['need'] as num?)?.toInt() ?? 0;
  int get _free => (widget.info['free'] as num?)?.toInt() ?? 0;
  bool get _enough => widget.info['enough'] == true;

  void _next() {
    setState(() => _error = null);
    switch (stage) {
      case _Stage.first:
        if (!NeneOS.I.accounts.verify(widget.user, _pw1.text)) {
          setState(() => _error = 'That password is incorrect.');
          return;
        }
        setState(() => stage = _Stage.second);
      case _Stage.second:
        if (_pw2.text != _pw1.text) {
          setState(() => _error = 'The passwords don’t match. Enter the same password again.');
          return;
        }
        if (!_enough) {
          setState(() => stage = _Stage.space);
          return;
        }
        _go(backup: true);
      case _Stage.space:
        _go(backup: false);
      default:
    }
  }

  Future<void> _go({required bool backup}) async {
    setState(() {
      _backup = backup;
      stage = _Stage.working;
      _pct = 0;
      _status = backup ? 'Backing up the system' : 'Restarting';
    });
    var code = 1;
    final out = <String>[];
    try {
      await for (final l in AdminService.request({
        'op': 'start',
        'user': widget.user.username,
        'name': widget.user.displayName,
        'password': _pw1.text,
        'password2': _pw2.text,
        'backup': backup,
      })) {
        if (l.startsWith('@@progress ')) {
          final p = l.substring(11);
          final sp = p.indexOf(' ');
          setState(() {
            _pct = (int.tryParse(sp < 0 ? p : p.substring(0, sp)) ?? 0) / 100;
            _status = sp < 0 ? _status : p.substring(sp + 1);
          });
        } else if (l.startsWith('@@exit ')) {
          code = int.tryParse(l.substring(7)) ?? 1;
        } else {
          out.add(l);
          if (code != 0) setState(() => _status = l);
        }
      }
    } catch (e) {
      out.add('$e');
    }
    if (!mounted) return;
    if (code == 0) {
      setState(() => _status = 'Restarting into Advanced Terminal…');
    } else {
      setState(() {
        stage = _Stage.failed;
        _error = out.isEmpty ? 'Something went wrong.' : out.last;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final u = widget.user;
    final working = stage == _Stage.working;
    return Center(
      child: Material(
        color: scheme.surfaceContainerHigh,
        elevation: 24,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: 520,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            // the band: who is asking, and for what
            Container(
              padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
              color: const Color(0xFF2F2340),
              child: Row(children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(color: const Color(0xFFFFB648), borderRadius: BorderRadius.circular(12)),
                  child: const Icon(Icons.admin_panel_settings, color: Color(0xFF2F2340), size: 28),
                ),
                const SizedBox(width: 14),
                const Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Administrator permission', style: TextStyle(color: Colors.white70, fontSize: 12)),
                    SizedBox(height: 2),
                    Text('Do you want to restart into Advanced Terminal?',
                        style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w600)),
                  ]),
                ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 18, 22, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _fact(scheme, Icons.terminal, 'NeneOS restarts into a root terminal, with no desktop.'),
                _fact(scheme, Icons.fiber_manual_record, 'Everything typed and shown there is recorded, with your name.'),
                _fact(
                    scheme,
                    Icons.inventory_2_outlined,
                    _enough
                        ? 'First, a backup of the system is taken (about ${InstallerService.size(_need)}), so it can be restored from Recovery.'
                        : 'There isn’t room for a system backup (${InstallerService.size(_need)} needed, ${InstallerService.size(_free)} free).'),
                _fact(scheme, Icons.restart_alt, 'Restart from there to come back to the desktop.'),
                const SizedBox(height: 14),
                if (!working) _account(scheme, u),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 0, 22, 18),
              child: switch (stage) {
                _Stage.first => _field(_pw1, 'Password', 'Enter your password'),
                _Stage.second => _field(_pw2, 'Password, again', 'Enter your password a second time to confirm'),
                _Stage.space => Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: scheme.errorContainer, borderRadius: BorderRadius.circular(10)),
                    child: Row(children: [
                      Icon(Icons.warning_amber_rounded, color: scheme.onErrorContainer),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Not enough free space for a backup: ${InstallerService.size(_need)} is needed and '
                          '${InstallerService.size(_free)} is free. Without a backup, changes made as root can’t be undone '
                          'from Recovery (only a full restore of NeneOS). Free some space, or continue without one.',
                          style: TextStyle(color: scheme.onErrorContainer),
                        ),
                      ),
                    ]),
                  ),
                _Stage.working => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(_status, style: const TextStyle(fontWeight: FontWeight.w500)),
                    const SizedBox(height: 8),
                    LinearProgressIndicator(value: _backup && _pct < 1 ? _pct : null, minHeight: 6, borderRadius: BorderRadius.circular(3)),
                    const SizedBox(height: 6),
                    Text(_backup ? 'Don’t turn off your PC. This can take several minutes.' : 'Don’t turn off your PC.',
                        style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                  ]),
                _Stage.failed => Text(_error ?? '', style: TextStyle(color: scheme.error)),
              },
            ),
            if (_error != null && stage != _Stage.failed)
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 0, 22, 12),
                child: Text(_error!, style: TextStyle(color: scheme.error)),
              ),
            if (!working)
              Container(
                padding: const EdgeInsets.fromLTRB(22, 12, 22, 14),
                color: scheme.surfaceContainer,
                child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  if (stage == _Stage.failed)
                    TextButton(
                      onPressed: () => setState(() {
                        stage = _Stage.first;
                        _pw1.clear();
                        _pw2.clear();
                        _error = null;
                      }),
                      child: const Text('Try again'),
                    ),
                  const SizedBox(width: 8),
                  OutlinedButton(onPressed: () => Navigator.pop(context), child: Text(stage == _Stage.failed ? 'Close' : 'No')),
                  const SizedBox(width: 8),
                  if (stage != _Stage.failed)
                    FilledButton(
                      style: stage == _Stage.space ? FilledButton.styleFrom(backgroundColor: scheme.error) : null,
                      onPressed: _next,
                      child: Text(switch (stage) {
                        _Stage.first => 'Next',
                        _Stage.second => 'Yes, restart',
                        _Stage.space => 'Continue without a backup',
                        _ => 'OK',
                      }),
                    ),
                ]),
              ),
          ]),
        ),
      ),
    );
  }

  Widget _fact(ColorScheme scheme, IconData icon, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 16, color: scheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant))),
        ]),
      );

  Widget _account(ColorScheme scheme, UserAccount u) => Row(children: [
        CircleAvatar(
          radius: 18,
          backgroundColor: Color(u.color),
          child: Text(u.displayName.characters.first.toUpperCase(), style: const TextStyle(color: Colors.white)),
        ),
        const SizedBox(width: 10),
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(u.displayName, style: const TextStyle(fontWeight: FontWeight.w600)),
          Text('${u.username} · Administrator', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
        ]),
      ]);

  Widget _field(TextEditingController c, String label, String hint) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: TextField(
          key: ValueKey(label),
          controller: c,
          autofocus: true,
          obscureText: true,
          decoration: InputDecoration(labelText: label, helperText: hint, border: const OutlineInputBorder()),
          onSubmitted: (_) => _next(),
        ),
      );
}

