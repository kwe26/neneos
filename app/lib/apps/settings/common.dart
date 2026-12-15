import 'package:material_ui/material_ui.dart';

import '../../core/accounts.dart';
import '../../core/os.dart';

class SGroup extends StatelessWidget {
  const SGroup({super.key, required this.title, required this.children, this.subtitle});
  final String title;
  final String? subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 6),
            child: Text(title, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
          ),
          if (subtitle != null)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 8),
              child: Text(subtitle!, style: theme.textTheme.bodySmall),
            ),
          Container(
            decoration: BoxDecoration(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.04),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5)),
            ),
            child: Column(
              children: [
                for (var i = 0; i < children.length; i++) ...[
                  if (i > 0) Divider(height: 1, indent: 16, endIndent: 16, color: theme.colorScheme.outlineVariant.withValues(alpha: 0.4)),
                  children[i],
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class SSwitch extends StatelessWidget {
  const SSwitch({super.key, required this.title, required this.value, required this.onChanged, this.subtitle, this.icon});
  final String title;
  final String? subtitle;
  final IconData? icon;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => SwitchListTile(
        secondary: icon == null ? null : Icon(icon),
        title: Text(title),
        subtitle: subtitle == null ? null : Text(subtitle!),
        value: value,
        onChanged: onChanged,
      );
}

class SChoice<T> extends StatelessWidget {
  const SChoice({super.key, required this.title, required this.value, required this.options, required this.onChanged, this.subtitle, this.icon});
  final String title;
  final String? subtitle;
  final IconData? icon;
  final T value;
  final Map<T, String> options;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) => ListTile(
        leading: icon == null ? null : Icon(icon),
        title: Text(title),
        subtitle: subtitle == null ? null : Text(subtitle!),
        // Long names (sound cards, keyboard layouts…) are cut short with "…"
        // here so the title keeps its room; the open menu shows them in full.
        trailing: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 240),
          child: DropdownButton<T>(
            value: options.containsKey(value) ? value : null,
            underline: const SizedBox(),
            borderRadius: BorderRadius.circular(12),
            menuMaxHeight: 420,
            selectedItemBuilder: (context) => [
              for (final e in options.entries)
                Align(
                  alignment: Alignment.centerRight,
                  child: Tooltip(
                    message: e.value,
                    child: Text(e.value, maxLines: 1, overflow: TextOverflow.ellipsis, softWrap: false),
                  ),
                ),
            ],
            items: [
              for (final e in options.entries)
                DropdownMenuItem(
                  value: e.key,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 360),
                    child: Text(e.value, maxLines: 2, overflow: TextOverflow.ellipsis),
                  ),
                ),
            ],
            onChanged: onChanged == null ? null : (v) => v == null ? null : onChanged!(v),
          ),
        ),
      );
}

class SSlider extends StatelessWidget {
  const SSlider({
    super.key,
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.divisions,
    this.label,
    this.icon,
    this.subtitle,
  });
  final String title;
  final String? subtitle;
  final IconData? icon;
  final double value, min, max;
  final int? divisions;
  final String Function(double)? label;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) => ListTile(
        leading: icon == null ? null : Icon(icon),
        title: Row(children: [
          Expanded(child: Text(title)),
          if (label != null) Text(label!(value), style: Theme.of(context).textTheme.bodySmall),
        ]),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (subtitle != null) Text(subtitle!),
            Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              divisions: divisions,
              label: label?.call(value),
              onChanged: onChanged,
            ),
          ],
        ),
      );
}

class SInfo extends StatelessWidget {
  const SInfo({super.key, required this.title, required this.value, this.icon});
  final String title;
  final String value;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => ListTile(
        leading: icon == null ? null : Icon(icon),
        title: Text(title),
        trailing: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: SelectableText(value, textAlign: TextAlign.right, style: Theme.of(context).textTheme.bodyMedium),
        ),
      );
}

class SAction extends StatelessWidget {
  const SAction({super.key, required this.title, required this.button, required this.onPressed, this.subtitle, this.icon, this.danger = false});
  final String title;
  final String? subtitle;
  final IconData? icon;
  final String button;
  final VoidCallback? onPressed;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      leading: icon == null ? null : Icon(icon),
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle!),
      trailing: danger
          ? FilledButton(
              style: FilledButton.styleFrom(backgroundColor: scheme.error, foregroundColor: scheme.onError),
              onPressed: onPressed,
              child: Text(button))
          : FilledButton.tonal(onPressed: onPressed, child: Text(button)),
    );
  }
}

// ---------------------------------------------------------------- dialogs

Future<bool> confirm(BuildContext context, String title, String body, {String ok = 'OK', bool danger = false}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(
          style: danger ? FilledButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error) : null,
          onPressed: () => Navigator.pop(c, true),
          child: Text(ok),
        ),
      ],
    ),
  );
  return r ?? false;
}

Future<String?> promptText(BuildContext context, String title,
    {String label = '', String initial = '', bool obscure = false, String ok = 'Save'}) {
  final ctl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 340,
        child: TextField(
          controller: ctl,
          autofocus: true,
          obscureText: obscure,
          decoration: InputDecoration(labelText: label),
          onSubmitted: (v) => Navigator.pop(c, v),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, ctl.text), child: Text(ok)),
      ],
    ),
  );
}

void snack(BuildContext context, String msg) {
  NeneOS.I.notify('Settings', msg, icon: Icons.settings_outlined);
}

/// Administrator approval for machine-wide changes ("User Account Control").
Future<bool> requireAdmin(BuildContext context, String reason) async {
  final os = NeneOS.I;
  final acc = os.accounts;
  if (!acc.hasAdmin) return true; // no administrator yet: first-run setup
  final me = os.user;
  if (me != null && me.isAdmin && !me.hasPassword) return true;
  final admins = acc.users.where((u) => u.isAdmin && !u.isGuest).toList();
  var chosen = (me != null && me.isAdmin) ? me : admins.first;
  final pw = TextEditingController();
  String? error;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, setState) => AlertDialog(
        icon: const Icon(Icons.admin_panel_settings_outlined, size: 36),
        title: const Text('Administrator approval'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(reason),
              const SizedBox(height: 14),
              if (admins.length > 1 || chosen.id != me?.id)
                DropdownButtonFormField<UserAccount>(
                  initialValue: chosen,
                  decoration: const InputDecoration(labelText: 'Administrator'),
                  items: [for (final a in admins) DropdownMenuItem(value: a, child: Text(a.displayName))],
                  onChanged: (v) => setState(() => chosen = v ?? chosen),
                ),
              if (chosen.hasPassword)
                TextField(
                  controller: pw,
                  autofocus: true,
                  obscureText: true,
                  decoration: InputDecoration(labelText: 'Password for ${chosen.displayName}', errorText: error),
                  onSubmitted: (_) {
                    if (acc.verify(chosen, pw.text)) {
                      Navigator.pop(c, true);
                    } else {
                      setState(() => error = 'Incorrect password');
                    }
                  },
                ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              if (acc.verify(chosen, pw.text)) {
                Navigator.pop(c, true);
              } else {
                setState(() => error = 'Incorrect password');
              }
            },
            child: const Text('Approve'),
          ),
        ],
      ),
    ),
  );
  return ok ?? false;
}

class ColorSwatchPicker extends StatelessWidget {
  const ColorSwatchPicker({super.key, required this.colors, required this.value, required this.onChanged});
  final List<int> colors;
  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          for (final c in colors)
            InkWell(
              customBorder: const CircleBorder(),
              onTap: () => onChanged(c),
              child: Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: Color(c),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: c == value ? Theme.of(context).colorScheme.onSurface : Colors.transparent,
                    width: 3,
                  ),
                ),
                child: c == value ? const Icon(Icons.check, color: Colors.white, size: 18) : null,
              ),
            ),
        ],
      );
}
