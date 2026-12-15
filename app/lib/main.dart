import 'package:material_ui/material_ui.dart';

import 'apps/registry.dart';
import 'core/os.dart';
import 'core/storage.dart';
import 'shell/root_terminal.dart';
import 'shell/shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Keep error reports short: a runaway recursion makes the default
  // reporter choke while parsing a huge stack trace.
  FlutterError.onError = (d) {
    final lines = (d.stack?.toString() ?? '').split('\n');
    final ours = lines.where((l) => l.contains('package:nene_shell')).take(20);
    debugPrint('FlutterError: ${d.exceptionAsString()}\n'
        '${(ours.isEmpty ? lines.take(20) : ours).join('\n')}');
  };
  // a one-time root boot (Settings › Advanced › Advanced Terminal): only the
  // recorded root terminal, no desktop
  if (isRootTerminalBoot) {
    runApp(const RootTerminalApp());
    return;
  }
  await Storage.init();
  final os = NeneOS.I;
  registerBuiltinApps(os.apps);
  await os.boot();
  runApp(const NeneApp());
}
