import 'dart:async';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../apps/settings/common.dart' show ColorSwatchPicker;
import '../apps/settings/pages.dart' show accentColors;
import '../core/accounts.dart';
import '../core/locale.dart';
import '../core/network.dart';
import '../core/os.dart';
import '../core/system_info.dart';
import '../core/wallpaper.dart';
import 'network_ui.dart';
import 'shell.dart';
import 'widgets.dart';

/// First start of an installed NeneOS (OOBE): keyboard, network, time zone,
/// the first account (an administrator, with a password), the look, a few
/// choices; then it signs in to the new account.
class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key});

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

enum _Step { welcome, keyboard, network, time, account, look, options, finish }

const _stepNames = {
  _Step.keyboard: 'Language',
  _Step.network: 'Network',
  _Step.time: 'Time zone',
  _Step.account: 'Account',
  _Step.look: 'Look',
  _Step.options: 'Privacy & options',
};

class _SetupScreenState extends State<SetupScreen> {
  NeneOS get os => NeneOS.I;
  _Step step = _Step.welcome;
  bool forward = true;

  // keyboard
  String layout = NeneOS.I.sys.keyboardLayout;

  // time
  String zone = LocaleService.current();
  List<String> zones = const [];
  final zoneSearch = TextEditingController();
  String? zoneError;

  // account
  final name = TextEditingController();
  final user = TextEditingController();
  final pw = TextEditingController();
  final pw2 = TextEditingController();
  final pcName = TextEditingController(text: NeneOS.I.sys.deviceName);
  bool userEdited = false;
  bool showPw = false;
  int color = avatarColors.first;
  String? accountError;

  // options
  bool guest = false;
  bool lockPassword = true;
  bool networkTime = true;

  String finishText = 'Getting things ready';

  void _osChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    os.addListener(_osChanged); // look changes (wallpaper, theme) redraw at once
    unawaited(LocaleService.zones().then((z) {
      if (mounted) setState(() => zones = z);
    }));
    name.addListener(() {
      if (!userEdited) user.text = name.text.trim().isEmpty ? '' : os.accounts.suggestUsername(name.text);
      setState(() => accountError = null);
    });
    for (final c in [user, pw, pw2]) {
      c.addListener(() => setState(() => accountError = null));
    }
  }

  @override
  void dispose() {
    os.removeListener(_osChanged);
    for (final c in [zoneSearch, name, user, pw, pw2, pcName]) {
      c.dispose();
    }
    super.dispose();
  }

  void go(_Step s) => setState(() {
        forward = s.index > step.index;
        step = s;
      });

  void next() {
    if (step == _Step.account) {
      final err = _checkAccount();
      if (err != null) {
        setState(() => accountError = err);
        return;
      }
    }
    if (step == _Step.options) {
      unawaited(_finish());
    }
    go(_Step.values[step.index + 1]);
  }

  String? _checkAccount() {
    if (name.text.trim().isEmpty) return 'Enter your name.';
    final u = os.accounts.checkUsername(user.text);
    if (u != null) return u;
    if (pw.text.length < 4) return 'Choose a password of at least 4 characters.';
    if (pw.text != pw2.text) return 'The passwords don’t match.';
    final pc = pcName.text.trim();
    if (!RegExp(r'^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$').hasMatch(pc)) {
      return 'The PC name may use letters, digits and "-" (not at the start or end).';
    }
    return null;
  }

  Future<void> _finish() async {
    final started = DateTime.now();
    UserAccount u;
    try {
      u = os.accounts.create(username: user.text, displayName: name.text, password: pw.text, isAdmin: true, color: color);
    } on AccountError catch (e) {
      setState(() {
        accountError = e.message;
        step = _Step.account;
      });
      return;
    }
    final pc = pcName.text.trim().toLowerCase();
    os.updateSys((s) => s
      ..guestEnabled = guest
      ..lockRequiresPassword = lockPassword
      ..showUserList = true
      ..deviceName = pc
      ..keyboardLayout = layout);
    setState(() => finishText = 'Setting up ${u.displayName}’s account');
    await LocaleService.setHostname(pc);
    if (networkTime) await LocaleService.enableNetworkTime();
    // a moment for the "getting ready" screen, like any good OOBE
    final left = const Duration(milliseconds: 3200) - DateTime.now().difference(started);
    if (left > Duration.zero) await Future.delayed(left ~/ 2);
    if (mounted) setState(() => finishText = 'Almost there');
    if (left > Duration.zero) await Future.delayed(left ~/ 2);
    os.completeSetup(u);
  }

  // ------------------------------------------------------------------ layout

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (step == _Step.finish) {
      return Stack(fit: StackFit.expand, children: [
        WallpaperView(id: os.prefs.wallpaper, fit: os.prefs.wallpaperFit, blur: true),
        ColoredBox(color: (os.prefs.darkMode ? Colors.black : Colors.white).withValues(alpha: 0.45)),
        TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: const Duration(milliseconds: 600),
          curve: Curves.easeOutCubic,
          builder: (_, v, child) => Opacity(opacity: v, child: Transform.scale(scale: 0.96 + 0.04 * v, child: child)),
          child: _finishing(theme),
        ),
      ]);
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 500),
          child: WallpaperView(key: ValueKey(os.prefs.wallpaper), id: os.prefs.wallpaper, fit: os.prefs.wallpaperFit, blur: true),
        ),
        ColoredBox(color: (os.prefs.darkMode ? Colors.black : Colors.white).withValues(alpha: 0.35)),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 980, maxWidth: 980, minHeight: 640, maxHeight: 640),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(24),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 30, sigmaY: 30),
                  child: Container(
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surface.withValues(alpha: 0.86),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5)),
                    ),
                    child: step == _Step.welcome ? _page(theme) : Row(children: [_rail(theme), Expanded(child: _page(theme))]),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _rail(ThemeData theme) {
    final scheme = theme.colorScheme;
    return Container(
      width: 230,
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
      padding: const EdgeInsets.fromLTRB(22, 26, 18, 22),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const CircleAvatar(radius: 17, backgroundImage: AssetImage('assets/nene.png')),
          const SizedBox(width: 10),
          Text('Set up NeneOS', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
        ]),
        const SizedBox(height: 30),
        for (final e in _stepNames.entries)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Row(children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 250),
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: e.key.index < step.index ? scheme.primary : Colors.transparent,
                  border: Border.all(color: e.key.index <= step.index ? scheme.primary : scheme.outline, width: 1.5),
                ),
                child: e.key.index < step.index
                    ? Icon(Icons.check, size: 15, color: scheme.onPrimary)
                    : Center(child: Text('${e.key.index}', style: theme.textTheme.labelSmall)),
              ),
              const SizedBox(width: 12),
              Text(e.value,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontWeight: e.key == step ? FontWeight.w600 : FontWeight.normal,
                    color: e.key.index <= step.index ? scheme.onSurface : scheme.onSurfaceVariant,
                  )),
            ]),
          ),
        const Spacer(),
        ValueListenableBuilder<DateTime>(
          valueListenable: os.clock,
          builder: (_, t, _) => Text('${formatTime(t)} · ${zone.replaceAll('_', ' ')}',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
        ),
      ]),
    );
  }

  Widget _page(ThemeData theme) {
    final body = switch (step) {
      _Step.welcome => _welcome(theme),
      _Step.keyboard => _keyboard(theme),
      _Step.network => _network(theme),
      _Step.time => _time(theme),
      _Step.account => _account(theme),
      _Step.look => _look(theme),
      _Step.options => _options(theme),
      _Step.finish => const SizedBox(),
    };
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 280),
      transitionBuilder: (child, a) => FadeTransition(
        opacity: a,
        child: SlideTransition(
          position: Tween(begin: Offset(forward ? 0.04 : -0.04, 0), end: Offset.zero).animate(a),
          child: child,
        ),
      ),
      child: KeyedSubtree(key: ValueKey(step), child: body),
    );
  }

  /// A step: title, subtitle, content, Back/Next.
  Widget _frame(ThemeData theme, String title, String subtitle, Widget content, {String nextLabel = 'Next', bool canNext = true}) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(36, 32, 36, 0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: theme.textTheme.headlineSmall),
          const SizedBox(height: 6),
          Text(subtitle, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        ]),
      ),
      const SizedBox(height: 20),
      Expanded(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 36), child: content)),
      Padding(
        padding: const EdgeInsets.fromLTRB(28, 12, 28, 22),
        child: Row(children: [
          TextButton(onPressed: () => go(_Step.values[step.index - 1]), child: const Text('Back')),
          const Spacer(),
          FilledButton(onPressed: canNext ? next : null, child: Text(nextLabel)),
        ]),
      ),
    ]);
  }

  // ------------------------------------------------------------------ steps

  Widget _welcome(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.all(48),
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        Container(
          decoration: BoxDecoration(shape: BoxShape.circle, boxShadow: [
            BoxShadow(color: theme.colorScheme.primary.withValues(alpha: 0.45), blurRadius: 40, spreadRadius: 2),
          ]),
          child: const CircleAvatar(radius: 64, backgroundImage: AssetImage('assets/nene.png')),
        ),
        const SizedBox(height: 30),
        Text('Hi there!', style: theme.textTheme.displaySmall),
        const SizedBox(height: 10),
        Text('Welcome to NeneOS. Let’s get your PC ready: it only takes a minute.',
            textAlign: TextAlign.center, style: theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        const SizedBox(height: 36),
        FilledButton.icon(
          onPressed: next,
          style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 18)),
          icon: const Icon(Icons.arrow_forward),
          label: const Text('Get started'),
        ),
      ]),
    );
  }

  Widget _keyboard(ThemeData theme) {
    final scheme = theme.colorScheme;
    return _frame(
      theme,
      'Language and keyboard',
      'Pick your English and the layout printed on your keyboard. Both can be changed later in Settings.',
      Column(children: [
        Row(children: [
          for (final l in _languages.entries) ...[
            Expanded(
              child: ChoiceChip(
                showCheckmark: false,
                avatar: Text(l.value.$1, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 11)),
                label: SizedBox(width: double.infinity, child: Text(l.key.replaceFirst('United States', 'US').replaceFirst('United Kingdom', 'UK'), textAlign: TextAlign.center)),
                selected: os.prefs.language == l.key,
                onSelected: (_) => _setLanguage(l.key),
              ),
            ),
            if (l.key != _languages.keys.last) const SizedBox(width: 8),
          ],
        ]),
        const SizedBox(height: 14),
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              border: Border.all(color: scheme.outlineVariant),
              borderRadius: BorderRadius.circular(14),
            ),
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 4),
              children: [
                for (final e in LocaleService.layouts.entries)
                  ListTile(
                    dense: true,
                    selected: layout == e.key,
                    selectedTileColor: scheme.primary.withValues(alpha: 0.12),
                    leading: Icon(layout == e.key ? Icons.radio_button_checked : Icons.radio_button_off, size: 20),
                    title: Text(e.value),
                    trailing: Text(e.key.toUpperCase().replaceAll(':', ' · '), style: theme.textTheme.labelSmall),
                    onTap: () {
                      setState(() => layout = e.key);
                      unawaited(LocaleService.applyKeyboard(e.key));
                    },
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        const TextField(decoration: InputDecoration(prefixIcon: Icon(Icons.keyboard_outlined), hintText: 'Type here to try it')),
      ]),
    );
  }

  /// English variants: flag, region, date format, keyboard.
  static const _languages = <String, (String, String, String, String)>{
    'English (United States)': ('US', 'United States', 'MM/dd/yyyy', 'us'),
    'English (United Kingdom)': ('UK', 'United Kingdom', 'dd/MM/yyyy', 'gb'),
    'English (India)': ('IN', 'India', 'dd/MM/yyyy', 'in:eng'),
  };

  void _setLanguage(String lang) {
    final l = _languages[lang]!;
    os.updatePrefs((p) => p
      ..language = lang
      ..region = l.$2
      ..dateFormat = l.$3
      ..use24h = lang != 'English (United States)');
    setState(() => layout = l.$4);
    unawaited(LocaleService.applyKeyboard(l.$4));
  }

  Widget _network(ThemeData theme) {
    final net = NetworkService.I;
    return ListenableBuilder(
      listenable: net,
      builder: (context, _) {
        final online = net.online || (!net.available && SystemInfo.online);
        return _frame(
          theme,
          'Let’s connect you to a network',
          'You’ll need the internet for apps from the Store, updates and the right time. You can also do this later.',
          ListView(children: [
            Card(
              elevation: 0,
              color: (online ? theme.colorScheme.primary : theme.colorScheme.surfaceContainerHighest).withValues(alpha: 0.14),
              child: ListTile(
                leading: Icon(networkIcon(net), color: online ? theme.colorScheme.primary : null),
                title: Text(online ? 'You’re connected' : 'Not connected yet'),
                subtitle: Text(networkLabel(net)),
              ),
            ),
            const SizedBox(height: 10),
            if (net.wifiHardware) ...[
              Text('Wi-Fi networks', style: theme.textTheme.titleSmall),
              const SizedBox(height: 4),
              WifiList(),
            ] else if (!online)
              ListTile(
                leading: const Icon(Icons.cable_outlined),
                title: const Text('Plug in a network cable'),
                subtitle: const Text('No Wi-Fi adapter was found on this PC.'),
              ),
          ]),
          nextLabel: online ? 'Next' : 'Skip for now',
        );
      },
    );
  }

  Widget _time(ThemeData theme) {
    final scheme = theme.colorScheme;
    final q = zoneSearch.text.trim().toLowerCase().replaceAll(' ', '_');
    final list = q.isEmpty ? zones : zones.where((z) => z.toLowerCase().contains(q)).toList();
    return _frame(
      theme,
      'Where are you?',
      'NeneOS uses your time zone for the clock and calendar.',
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          ValueListenableBuilder<DateTime>(
            valueListenable: os.clock,
            builder: (_, t, _) => Text(formatTime(t), style: theme.textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w300)),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(zone.replaceAll('_', ' '), style: theme.textTheme.titleMedium),
              ValueListenableBuilder<DateTime>(
                valueListenable: os.clock,
                builder: (_, t, _) => Text('${formatLongDate(t)} · UTC${_offset(t.timeZoneOffset)}',
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              ),
            ]),
          ),
          const Text('24-hour'),
          Switch(value: os.prefs.use24h, onChanged: (v) => os.updatePrefs((p) => p.use24h = v)),
        ]),
        if (zoneError != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(zoneError!, style: TextStyle(color: scheme.error))),
        const SizedBox(height: 12),
        TextField(
          controller: zoneSearch,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search for a city or region'),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: Container(
            decoration: BoxDecoration(border: Border.all(color: scheme.outlineVariant), borderRadius: BorderRadius.circular(14)),
            child: zones.isEmpty
                ? const Center(child: CircularProgressIndicator())
                : ListView.builder(
                    itemCount: list.length,
                    itemExtent: 40,
                    itemBuilder: (_, i) {
                      final z = list[i];
                      final slash = z.lastIndexOf('/');
                      return ListTile(
                        dense: true,
                        selected: z == zone,
                        selectedTileColor: scheme.primary.withValues(alpha: 0.12),
                        title: Text(z.substring(slash + 1).replaceAll('_', ' ')),
                        trailing: Text(slash > 0 ? z.substring(0, slash).replaceAll('_', ' ') : '', style: theme.textTheme.labelSmall),
                        onTap: () async {
                          setState(() {
                            zone = z;
                            zoneError = null;
                          });
                          final err = await LocaleService.setZone(z);
                          if (!mounted) return;
                          setState(() => zoneError = err);
                          os.clock.value = DateTime.now();
                        },
                      );
                    },
                  ),
          ),
        ),
      ]),
    );
  }

  static String _offset(Duration d) {
    if (d == Duration.zero) return '';
    final m = d.inMinutes.abs();
    return '${d.isNegative ? '−' : '+'}${m ~/ 60}${m % 60 == 0 ? '' : ':${two(m % 60)}'}';
  }

  Widget _account(ThemeData theme) {
    final scheme = theme.colorScheme;
    final initials = name.text.trim().isEmpty
        ? '?'
        : name.text.trim().split(RegExp(r'\s+')).take(2).map((p) => p[0].toUpperCase()).join();
    return _frame(
      theme,
      'Who’s going to use this PC?',
      'This is the administrator account: it can install apps, change system settings and add more people later.',
      ListView(children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Column(children: [
            CircleAvatar(
              radius: 42,
              backgroundColor: Color(color),
              child: Text(initials, style: theme.textTheme.headlineMedium?.copyWith(color: Colors.black87)),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: 132,
              child: Wrap(spacing: 6, runSpacing: 6, alignment: WrapAlignment.center, children: [
                for (final c in avatarColors.take(8))
                  GestureDetector(
                    onTap: () => setState(() => color = c),
                    child: Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(
                        color: Color(c),
                        shape: BoxShape.circle,
                        border: Border.all(color: c == color ? scheme.onSurface : Colors.transparent, width: 2),
                      ),
                    ),
                  ),
              ]),
            ),
          ]),
          const SizedBox(width: 28),
          Expanded(
            child: Column(children: [
              TextField(
                controller: name,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Your name', prefixIcon: Icon(Icons.badge_outlined)),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: user,
                onChanged: (_) => userEdited = true,
                decoration: const InputDecoration(labelText: 'User name', prefixIcon: Icon(Icons.alternate_email), helperText: 'Lower-case letters and digits; used for your folder.'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: pw,
                obscureText: !showPw,
                decoration: InputDecoration(
                  labelText: 'Password',
                  prefixIcon: const Icon(Icons.lock_outline),
                  suffixIcon: IconButton(
                    icon: Icon(showPw ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                    onPressed: () => setState(() => showPw = !showPw),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: pw2,
                obscureText: !showPw,
                onSubmitted: (_) => next(),
                decoration: const InputDecoration(labelText: 'Confirm password', prefixIcon: Icon(Icons.lock_reset_outlined)),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: pcName,
                decoration: const InputDecoration(labelText: 'PC name', prefixIcon: Icon(Icons.computer_outlined), helperText: 'How this PC shows up on the network.'),
              ),
              if (accountError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Row(children: [
                    Icon(Icons.error_outline, color: scheme.error, size: 18),
                    const SizedBox(width: 8),
                    Expanded(child: Text(accountError!, style: TextStyle(color: scheme.error))),
                  ]),
                ),
            ]),
          ),
        ]),
      ]),
    );
  }

  Widget _look(ThemeData theme) {
    final scheme = theme.colorScheme;
    final p = os.prefs;
    Widget mode(bool dark, String label) => Expanded(
          child: GestureDetector(
            onTap: () => os.updatePrefs((p) => p.darkMode = dark),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              height: 92,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                color: dark ? const Color(0xFF1B1822) : const Color(0xFFF6F2F7),
                border: Border.all(color: p.darkMode == dark ? scheme.primary : scheme.outlineVariant, width: p.darkMode == dark ? 3 : 1),
              ),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(dark ? Icons.dark_mode_outlined : Icons.light_mode_outlined, color: dark ? Colors.white : Colors.black87),
                const SizedBox(width: 10),
                Text(label, style: TextStyle(color: dark ? Colors.white : Colors.black87, fontSize: 16, fontWeight: FontWeight.w500)),
              ]),
            ),
          ),
        );
    return _frame(
      theme,
      'Make it yours',
      'Choose a theme, a colour and a wallpaper. Everything can be changed later in Settings › Personalization.',
      ListView(children: [
        Row(children: [mode(true, 'Dark'), const SizedBox(width: 14), mode(false, 'Light')]),
        const SizedBox(height: 20),
        Text('Accent colour', style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        ColorSwatchPicker(colors: accentColors, value: p.accent, onChanged: (c) => os.updatePrefs((p) => p.accent = c)),
        const SizedBox(height: 20),
        Text('Wallpaper', style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        GridView.count(
          crossAxisCount: 3,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 16 / 10,
          children: [
            for (final e in wallpapers.entries)
              GestureDetector(
                onTap: () => os.updatePrefs((p) => p.wallpaper = e.key),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: p.wallpaper == e.key ? scheme.primary : Colors.transparent, width: 3),
                    image: DecorationImage(image: AssetImage(wallpaperAsset(e.key, thumb: true)), fit: BoxFit.cover),
                  ),
                  alignment: Alignment.bottomLeft,
                  padding: const EdgeInsets.all(8),
                  child: Text(e.value, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, shadows: [Shadow(blurRadius: 6)])),
                ),
              ),
          ],
        ),
      ]),
    );
  }

  Widget _options(ThemeData theme) {
    return _frame(
      theme,
      'A few choices',
      'NeneOS sends nothing about you anywhere: there is no telemetry and no online account.',
      ListView(children: [
        SwitchListTile(
          secondary: const Icon(Icons.lock_clock_outlined),
          title: const Text('Ask for my password after locking'),
          subtitle: const Text('When the screen locks or the PC wakes up.'),
          value: lockPassword,
          onChanged: (v) => setState(() => lockPassword = v),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.person_outline),
          title: const Text('Guest account'),
          subtitle: const Text('Let others use the PC without an account. Their files are wiped when they sign out.'),
          value: guest,
          onChanged: (v) => setState(() => guest = v),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.update),
          title: const Text('Set the time automatically'),
          subtitle: const Text('From internet time servers (NTP).'),
          value: networkTime,
          onChanged: (v) => setState(() => networkTime = v),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.animation),
          title: const Text('Animations'),
          subtitle: const Text('Turn off for slower PCs, or if motion bothers you.'),
          value: !os.prefs.reduceMotion,
          onChanged: (v) => os.updatePrefs((p) => p.reduceMotion = !v),
        ),
      ]),
      nextLabel: 'Finish',
    );
  }

  Widget _finishing(ThemeData theme) {
    return Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.center, children: [
      CircleAvatar(
        radius: 56,
        backgroundColor: Color(color),
        child: Text(name.text.trim().isEmpty ? '?' : name.text.trim().split(RegExp(r'\s+')).take(2).map((p) => p[0].toUpperCase()).join(),
            style: theme.textTheme.headlineMedium?.copyWith(color: Colors.black87)),
      ),
      const SizedBox(height: 24),
      Text('Hi, ${name.text.trim().split(RegExp(r'\s+')).first}', style: theme.textTheme.displaySmall),
      const SizedBox(height: 10),
      AnimatedSwitcher(
        duration: const Duration(milliseconds: 400),
        child: Text(finishText, key: ValueKey(finishText), style: theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
      ),
      const SizedBox(height: 30),
      SizedBox(width: 260, child: LinearProgressIndicator(borderRadius: BorderRadius.circular(4), minHeight: 4)),
      const SizedBox(height: 18),
      Text('Don’t turn off your PC', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
      if (accountError != null) ...[
        const SizedBox(height: 16),
        Text(accountError!, style: TextStyle(color: theme.colorScheme.error)),
      ],
    ]);
  }
}
