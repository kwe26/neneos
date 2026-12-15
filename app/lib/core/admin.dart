import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// The root side of administrator actions (nene-admin.socket). It keeps its
/// own record of administrator passwords, since every NeneOS account runs as
/// the one kiosk user and the kiosk's account file can't be trusted for root.
class AdminService {
  static const socketPath = '/run/nene-admin.sock';

  /// Lines of output; the last one is "@@exit <code>".
  static Stream<String> request(Map<String, Object?> req) async* {
    final sock = await Socket.connect(InternetAddress(socketPath, type: InternetAddressType.unix), 0);
    sock.write('${jsonEncode(req)}\n');
    await sock.flush();
    yield* sock.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter());
  }

  /// (exit code, output lines without the exit line)
  static Future<(int, List<String>)> call(Map<String, Object?> req) async {
    final lines = <String>[];
    var code = 1;
    try {
      await for (final l in request(req)) {
        if (l.startsWith('@@exit ')) {
          code = int.tryParse(l.substring(7)) ?? 1;
        } else {
          lines.add(l);
        }
      }
    } catch (e) {
      lines.add('The administrator service isn’t available ($e).');
    }
    return (code, lines);
  }

  /// Tell the root side an administrator's password (only taken the first
  /// time it sees this administrator).
  static void enroll(String user, String password) {
    if (password.isEmpty) return;
    unawaited(call({'op': 'enroll', 'user': user, 'password': password}));
  }

  /// [by], an enrolled administrator, approves [user] as administrator:
  /// it is enrolled at its next sign-in (or right away by [enroll]).
  static Future<bool> grant(String by, String byPassword, String user) async {
    if (byPassword.isEmpty) return false;
    final (code, _) = await call({'op': 'grant', 'by': by, 'password': byPassword, 'user': user});
    return code == 0;
  }

  static Future<void> revoke(String by, String byPassword, String user) async {
    if (byPassword.isEmpty) return;
    await call({'op': 'revoke', 'by': by, 'password': byPassword, 'user': user});
  }

  /// Approve and enroll in order (a new administrator made by another).
  static void grantAndEnroll(String by, String byPassword, String user, String password) {
    unawaited(() async {
      await grant(by, byPassword, user);
      await call({'op': 'enroll', 'user': user, 'password': password});
    }());
  }

  static Future<void> change(String user, String old, String password) async {
    await call({'op': 'change', 'user': user, 'old': old, 'new': password});
  }

  static Future<Map<String, dynamic>?> check(String user) async {
    final (code, lines) = await call({'op': 'check', 'user': user});
    if (code != 0 || lines.isEmpty) return null;
    try {
      return jsonDecode(lines.last) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }
}
