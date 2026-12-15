import 'package:flutter/foundation.dart';

import '../core/os.dart';
import 'wm.dart';

/// Alt+Tab: the window switcher's state. Keys come from the native key
/// grabber (linux/runner/nene_keys.cc), which holds the keyboard from the
/// first Alt+Tab until Alt is released, so this works over X11 apps too.
class WindowSwitcher extends ChangeNotifier {
  WindowSwitcher._();
  static final WindowSwitcher I = WindowSwitcher._();

  bool open = false;
  List<WinEntry> items = const [];
  int index = 0;

  NeneOS get _os => NeneOS.I;

  /// Most recently used first: visible windows top-down, then minimized ones.
  List<WinEntry> _order() {
    final wins = _os.wm.windows.where((w) => !w.closing).toList().reversed;
    return [...wins.where((w) => !w.minimized), ...wins.where((w) => w.minimized)];
  }

  void step(int d) {
    final os = _os;
    if (os.locked || os.user == null) return;
    if (!open) {
      items = _order();
      if (items.isEmpty) return;
      open = true;
      os.toggleLauncher(false);
      os.toggleQuick(false);
      // the first Alt+Tab goes to the previous window (the active one is first)
      final activeFirst = items.first.id == os.wm.activeId && !items.first.minimized;
      index = activeFirst ? (d > 0 ? 1 : items.length - 1) : (d > 0 ? 0 : items.length - 1);
      index = index % items.length;
    } else {
      index = (index + d) % items.length;
      if (index < 0) index += items.length;
    }
    notifyListeners();
  }

  void select(int i) {
    if (!open || i < 0 || i >= items.length) return;
    index = i;
    commit();
  }

  void commit() {
    if (!open) return;
    final w = index < items.length ? items[index] : null;
    _close();
    if (w != null && _os.wm.windows.contains(w)) _os.wm.focus(w);
  }

  void cancel() => _close();

  void _close() {
    open = false;
    items = const [];
    notifyListeners();
  }
}
