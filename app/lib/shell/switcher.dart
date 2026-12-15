import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../wm/switcher.dart';
import '../wm/wm.dart';
import 'widgets.dart';

/// The Alt+Tab panel: one card per window (a live snapshot for Linux and
/// Android apps, the app icon otherwise), centred on screen.
class SwitcherLayer extends StatelessWidget {
  const SwitcherLayer({super.key});

  static const _card = Size(176, 150);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: WindowSwitcher.I,
      builder: (context, _) {
        final s = WindowSwitcher.I;
        // Always Positioned: the shell's Stack sizes itself from its
        // non-positioned children, and a bare 0x0 box here collapsed the
        // whole desktop to nothing (black screen).
        if (!s.open || s.items.isEmpty) return const Positioned(left: 0, top: 0, child: SizedBox.shrink());
        final scheme = Theme.of(context).colorScheme;
        final screen = MediaQuery.sizeOf(context);
        final perRow = math.max(1, math.min(s.items.length, ((screen.width - 120) / (_card.width + 12)).floor()));
        return Positioned.fill(
          child: Container(
            color: Colors.black.withValues(alpha: 0.25),
            alignment: Alignment.center,
            child: Material(
              elevation: 12,
              color: scheme.surfaceContainerHigh.withValues(alpha: 0.97),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(22),
                side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
              ),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: perRow * (_card.width + 12),
                    maxHeight: screen.height - 160,
                  ),
                  child: SingleChildScrollView(
                    child: Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        for (var i = 0; i < s.items.length; i++)
                          _Card(w: s.items[i], selected: i == s.index, onTap: () => s.select(i)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.w, required this.selected, required this.onTap});
  final WinEntry w;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final snap = w.snapshot;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 90),
        width: SwitcherLayer._card.width,
        height: SwitcherLayer._card.height,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: selected ? scheme.primaryContainer.withValues(alpha: 0.55) : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: selected ? scheme.primary : Colors.transparent, width: 2),
        ),
        child: Column(children: [
          Expanded(
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(8),
              ),
              clipBehavior: Clip.antiAlias,
              alignment: Alignment.center,
              child: snap != null && w.isX11
                  ? RawImage(image: snap, fit: BoxFit.contain, filterQuality: FilterQuality.medium)
                  : WindowIcon(w, size: 48),
            ),
          ),
          const SizedBox(height: 6),
          Row(children: [
            WindowIcon(w, size: 18),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                w.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: w.minimized ? scheme.onSurfaceVariant : scheme.onSurface,
                ),
              ),
            ),
          ]),
        ]),
      ),
    );
  }
}
