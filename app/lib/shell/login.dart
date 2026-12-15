import 'package:material_ui/material_ui.dart';

import '../core/accounts.dart';
import '../core/os.dart';
import '../core/wallpaper.dart';
import 'widgets.dart';

/// Sign-in and lock screen.
class LoginScreen extends StatefulWidget {
  LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  UserAccount? _selected;
  final _pw = TextEditingController();
  final _focus = FocusNode();
  String? _error;
  bool _revealed = false; // lock screen: clock first, then sign-in

  NeneOS get os => NeneOS.I;
  bool get _locking => os.user != null;

  List<UserAccount> get _users {
    final list = os.accounts.users.where((u) => !u.isGuest || os.sys.guestEnabled).toList();
    return list.isEmpty ? [os.accounts.guest] : list;
  }

  @override
  void initState() {
    super.initState();
    _selected = os.user ?? os.accounts.byId(os.sys.lastUserId) ?? _users.first;
    if (!_users.contains(_selected)) _selected = _users.first;
    _revealed = !_locking;
  }

  @override
  void dispose() {
    _pw.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool get _needsPassword {
    final u = _selected;
    if (u == null || !u.hasPassword) return false;
    if (_locking && !os.sys.lockRequiresPassword) return false;
    return true;
  }

  void _submit() {
    final u = _selected;
    if (u == null) return;
    if (_locking && os.user?.id == u.id) {
      if (!os.unlock(_pw.text)) {
        setState(() => _error = 'The password is incorrect. Try again.');
        _pw.clear();
        _focus.requestFocus();
      }
      return;
    }
    if (!os.accounts.verify(u, _pw.text)) {
      setState(() => _error = 'The password is incorrect. Try again.');
      _pw.clear();
      _focus.requestFocus();
      return;
    }
    if (_locking) {
      os.signOut().then((_) => os.login(u));
    } else {
      os.login(u);
    }
  }

  void _select(UserAccount u) {
    setState(() {
      _selected = u;
      _error = null;
      _pw.clear();
    });
    if (u.hasPassword) WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final u = _selected!;
    return Material(
      color: Colors.transparent,
      child: GestureDetector(
        onTap: () => setState(() => _revealed = true),
        child: Stack(
          fit: StackFit.expand,
          children: [
            WallpaperView(id: os.prefs.wallpaper, fit: os.prefs.wallpaperFit, blur: true),
            AnimatedContainer(
              duration: os.anim(250),
              color: Colors.black.withValues(alpha: _revealed ? 0.55 : 0.25),
            ),
            // Clock
            AnimatedAlign(
              duration: os.anim(300),
              curve: Curves.easeOutCubic,
              alignment: _revealed ? const Alignment(0, -0.82) : const Alignment(0, -0.35),
              child: ValueListenableBuilder<DateTime>(
                valueListenable: os.clock,
                builder: (_, t, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(formatTime(t, seconds: false),
                        style: theme.textTheme.displayLarge?.copyWith(
                            color: Colors.white, fontWeight: FontWeight.w200, fontSize: _revealed ? 64 : 110)),
                    Text(formatLongDate(t), style: theme.textTheme.titleLarge?.copyWith(color: Colors.white70)),
                  ],
                ),
              ),
            ),
            if (!_revealed)
              Align(
                alignment: const Alignment(0, 0.85),
                child: Text('Click or press any key to unlock',
                    style: theme.textTheme.bodyMedium?.copyWith(color: Colors.white70)),
              ),
            if (_revealed)
              Center(
                child: SizedBox(
                  width: 340,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(height: 60),
                      UserAvatar(u, size: 128),
                      const SizedBox(height: 16),
                      Text(u.displayName,
                          style: theme.textTheme.headlineSmall?.copyWith(color: Colors.white, fontWeight: FontWeight.w500)),
                      Text(_locking && os.user?.id == u.id ? 'Locked' : u.typeLabel,
                          style: const TextStyle(color: Colors.white60)),
                      const SizedBox(height: 22),
                      if (_needsPassword)
                        TextField(
                          controller: _pw,
                          focusNode: _focus,
                          autofocus: true,
                          obscureText: true,
                          onSubmitted: (_) => _submit(),
                          style: const TextStyle(color: Colors.white),
                          decoration: InputDecoration(
                            hintText: 'Password',
                            hintStyle: const TextStyle(color: Colors.white54),
                            errorText: _error,
                            filled: true,
                            fillColor: Colors.white.withValues(alpha: 0.12),
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
                            suffixIcon: IconButton(
                              onPressed: _submit,
                              icon: const Icon(Icons.arrow_forward, color: Colors.white),
                            ),
                          ),
                        )
                      else
                        FilledButton.icon(
                          style: FilledButton.styleFrom(minimumSize: const Size(200, 46)),
                          onPressed: _submit,
                          icon: Icon(_locking && os.user?.id == u.id ? Icons.lock_open : Icons.login),
                          label: Text(_locking && os.user?.id == u.id ? 'Unlock' : 'Sign in'),
                        ),
                    ],
                  ),
                ),
              ),
            // Users
            if (_revealed && os.sys.showUserList)
              Positioned(
                left: 24,
                bottom: 24,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final x in _users)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => _select(x),
                          child: Container(
                            width: 230,
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: x.id == u.id ? Colors.white.withValues(alpha: 0.18) : Colors.transparent,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(children: [
                              UserAvatar(x, size: 36),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(x.displayName, style: const TextStyle(color: Colors.white)),
                                    if (os.user?.id == x.id)
                                      const Text('Signed in', style: TextStyle(color: Colors.white60, fontSize: 11)),
                                  ],
                                ),
                              ),
                            ]),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            if (_revealed)
              Positioned(
                right: 24,
                bottom: 24,
                child: Row(children: [
                  if (_locking)
                    TextButton.icon(
                      onPressed: () => os.signOut(),
                      icon: const Icon(Icons.logout, color: Colors.white),
                      label: const Text('Sign out', style: TextStyle(color: Colors.white)),
                    ),
                  IconButton(
                    tooltip: 'Restart',
                    onPressed: () => os.power('reboot'),
                    icon: const Icon(Icons.restart_alt, color: Colors.white),
                  ),
                  IconButton(
                    tooltip: 'Shut down',
                    onPressed: () => os.power('poweroff'),
                    icon: const Icon(Icons.power_settings_new, color: Colors.white),
                  ),
                ]),
              ),
            // keyboard: any key reveals
            if (!_revealed)
              Focus(
                autofocus: true,
                onKeyEvent: (_, _) {
                  setState(() => _revealed = true);
                  return KeyEventResult.handled;
                },
                child: const SizedBox.expand(),
              ),
          ],
        ),
      ),
    );
  }
}
