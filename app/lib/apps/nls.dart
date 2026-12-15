import 'package:material_ui/material_ui.dart';

import '../core/os.dart';
import '../shell/widgets.dart';
import '../wm/wm.dart';
import '../x11/bridge.dart';

/// NeneLinuxSystem control center: sets up the X11 pathway and shows the
/// Linux apps / windows it relays into NeneOS.
class NlsApp extends StatelessWidget {
  const NlsApp({super.key, required this.window});
  final WinEntry window;

  @override
  Widget build(BuildContext context) {
    final os = NeneOS.I;
    return AnimatedBuilder(
      animation: Listenable.merge([os.x11, os.wm, os.apps]),
      builder: (context, _) {
        final x = os.x11;
        final theme = Theme.of(context);
        return ListView(
          padding: const EdgeInsets.all(20),
          children: [
            _RelayBanner(active: x.enabled, busy: x.busy),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('NeneLinuxSystem', style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600)),
                      Text(
                        x.enabled
                            ? 'X11 pathway open on ${x.display}. Linux windows are relayed into NeneOS frames.'
                            : (x.busy ? 'Setting up the X11 pathway…' : 'The X11 pathway is closed.'),
                        style: theme.textTheme.bodyMedium,
                      ),
                    ],
                  ),
                ),
                if (x.enabled)
                  OutlinedButton.icon(
                    onPressed: os.disableLinuxApps,
                    icon: const Icon(Icons.link_off),
                    label: const Text('Turn off'),
                  )
                else
                  FilledButton.icon(
                    onPressed: x.busy ? null : () => os.enableLinuxApps(openWindow: false),
                    icon: const Icon(Icons.link),
                    label: Text(x.error != null ? 'Retry' : 'Turn on'),
                  ),
              ],
            ),
            if (x.steps.isNotEmpty) ...[
              const SizedBox(height: 16),
              Card(
                elevation: 0,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.04),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(children: [for (final s in x.steps) _StepTile(step: s)]),
                ),
              ),
            ],
            if (x.enabled) ...[
              const SizedBox(height: 20),
              Text('Active Linux windows', style: theme.textTheme.titleMedium),
              const SizedBox(height: 6),
              if (x.windows.isEmpty)
                Text('No Linux windows yet. Launch an app below.', style: theme.textTheme.bodySmall)
              else
                for (final w in x.windows)
                  ListTile(
                    leading: WindowIcon(w, size: 32),
                    title: Text(w.title),
                    subtitle: Text('WM_CLASS ${w.wmClass ?? '?'} · X window 0x${w.xid!.toRadixString(16)}'
                        '${w.minimized ? ' · minimized' : (w.xShown ? ' · visible' : ' · behind NeneOS UI')}'),
                    trailing: Wrap(children: [
                      IconButton(tooltip: 'Show', onPressed: () => os.wm.focus(w), icon: const Icon(Icons.open_in_new)),
                      IconButton(tooltip: 'Close', onPressed: () => os.wm.close(w), icon: const Icon(Icons.close)),
                      IconButton(tooltip: 'Force quit', onPressed: () => os.x11.kill(w), icon: const Icon(Icons.dangerous_outlined)),
                    ]),
                  ),
              const SizedBox(height: 20),
              Row(children: [
                Text('Linux applications (${os.apps.linux.length})', style: theme.textTheme.titleMedium),
                const Spacer(),
                TextButton.icon(onPressed: os.apps.scanLinux, icon: const Icon(Icons.refresh), label: const Text('Rescan')),
              ]),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final a in os.apps.linux)
                    SizedBox(
                      width: 200,
                      child: Card(
                        elevation: 0,
                        color: theme.colorScheme.onSurface.withValues(alpha: 0.05),
                        child: ListTile(
                          leading: LinuxIcon(app: a, size: 32),
                          title: Text(a.name, overflow: TextOverflow.ellipsis),
                          subtitle: Text(a.binary, overflow: TextOverflow.ellipsis),
                          onTap: () => os.launchLinux(a),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}

class _StepTile extends StatelessWidget {
  const _StepTile({required this.step});
  final SetupStep step;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final icon = switch (step.status) {
      StepStatus.pending => Icon(Icons.radio_button_unchecked, color: scheme.outline),
      StepStatus.running => const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5)),
      StepStatus.done => Icon(Icons.check_circle, color: scheme.primary),
      StepStatus.failed => Icon(Icons.error, color: scheme.error),
    };
    return ListTile(
      dense: true,
      leading: SizedBox(width: 24, child: Center(child: icon)),
      title: Text(step.label),
      subtitle: step.detail.isEmpty
          ? null
          : Text(step.detail, style: TextStyle(color: step.status == StepStatus.failed ? scheme.error : null)),
    );
  }
}

/// Nene logo <-> X11 relay graphic.
class _RelayBanner extends StatefulWidget {
  const _RelayBanner({required this.active, required this.busy});
  final bool active;
  final bool busy;

  @override
  State<_RelayBanner> createState() => _RelayBannerState();
}

class _RelayBannerState extends State<_RelayBanner> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final on = widget.active || widget.busy;
    return Container(
      height: 130,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: LinearGradient(colors: [
          scheme.primary.withValues(alpha: 0.25),
          scheme.tertiary.withValues(alpha: 0.15),
        ]),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _Badge(child: ClipOval(child: Image.asset('assets/nene.png', fit: BoxFit.cover)), label: 'NeneOS'),
          SizedBox(
            width: 220,
            height: 40,
            child: AnimatedBuilder(
              animation: _c,
              builder: (_, _) => CustomPaint(painter: _RelayPainter(on ? _c.value : -1, scheme.primary, scheme.outline)),
            ),
          ),
          _Badge(
            label: 'X11',
            child: Container(
              decoration: BoxDecoration(shape: BoxShape.circle, color: on ? scheme.primary : scheme.outline),
              alignment: Alignment.center,
              child: Text('X', style: TextStyle(color: scheme.onPrimary, fontSize: 34, fontWeight: FontWeight.w800)),
            ),
          ),
        ],
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.child, required this.label});
  final Widget child;
  final String label;

  @override
  Widget build(BuildContext context) => Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox(width: 64, height: 64, child: child),
          const SizedBox(height: 6),
          Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
        ],
      );
}

class _RelayPainter extends CustomPainter {
  _RelayPainter(this.t, this.color, this.idle);
  final double t;
  final Color color;
  final Color idle;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    final line = Paint()
      ..color = (t < 0 ? idle : color).withValues(alpha: 0.5)
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    for (double x = 8; x < size.width - 8; x += 14) {
      canvas.drawLine(Offset(x, y), Offset(x + 6, y), line);
    }
    if (t < 0) return;
    final dot = Paint()..color = color;
    for (var k = 0; k < 3; k++) {
      final p = (t + k / 3) % 1;
      canvas.drawCircle(Offset(8 + p * (size.width - 16), y - 6), 4, dot);
      canvas.drawCircle(Offset(size.width - 8 - p * (size.width - 16), y + 6), 4, dot..color = color.withValues(alpha: 0.6));
      dot.color = color;
    }
  }

  @override
  bool shouldRepaint(_RelayPainter old) => old.t != t || old.color != color;
}
