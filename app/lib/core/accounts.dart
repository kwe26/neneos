import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'admin.dart';
import 'storage.dart';

class AccountError implements Exception {
  AccountError(this.message);
  final String message;
  @override
  String toString() => message;
}

class UserAccount {
  UserAccount({
    required this.id,
    required this.username,
    required this.displayName,
    required this.color,
    this.isAdmin = false,
    this.isGuest = false,
    this.passwordHash,
    this.salt,
    DateTime? created,
    this.lastLogin,
  }) : created = created ?? DateTime.now();

  final String id;
  final String username;
  String displayName;
  int color;
  bool isAdmin;
  final bool isGuest;
  String? passwordHash;
  String? salt;
  final DateTime created;
  DateTime? lastLogin;

  bool get hasPassword => (passwordHash ?? '').isNotEmpty;

  String get initials {
    final parts = displayName.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return (parts[0][0] + parts[1][0]).toUpperCase();
  }

  String get typeLabel => isGuest ? 'Guest' : (isAdmin ? 'Administrator' : 'Standard user');

  Map<String, dynamic> toJson() => {
        'id': id,
        'username': username,
        'displayName': displayName,
        'color': color,
        'isAdmin': isAdmin,
        'isGuest': isGuest,
        'passwordHash': passwordHash,
        'salt': salt,
        'created': created.toIso8601String(),
        'lastLogin': lastLogin?.toIso8601String(),
      };

  static UserAccount fromJson(Map<String, dynamic> j) => UserAccount(
        id: j['id'] as String,
        username: j['username'] as String,
        displayName: j['displayName'] as String? ?? j['username'] as String,
        color: j['color'] as int? ?? 0xFFFF8FB1,
        isAdmin: j['isAdmin'] as bool? ?? false,
        isGuest: j['isGuest'] as bool? ?? false,
        passwordHash: j['passwordHash'] as String?,
        salt: j['salt'] as String?,
        created: DateTime.tryParse(j['created'] as String? ?? ''),
        lastLogin: DateTime.tryParse(j['lastLogin'] as String? ?? ''),
      );
}

const avatarColors = <int>[
  0xFFFF8FB1, 0xFFFFB86B, 0xFFFFE066, 0xFF7BE495, 0xFF5CD6E8, 0xFF6C9CFF,
  0xFFA78BFA, 0xFFF472B6, 0xFF94A3B8, 0xFFEF4444, 0xFF10B981, 0xFF0EA5E9,
];

/// NeneOS accounts. They are shell-level accounts: every account runs inside
/// the same sandboxed Linux user (webos) but gets its own settings, home
/// directory (~/users/<name>) and password.
class AccountManager extends ChangeNotifier {
  final List<UserAccount> users = [];
  static const _file = 'accounts.json';

  void load() {
    users.clear();
    final j = Storage.readJson(_file);
    if (j != null) {
      for (final u in (j['users'] as List? ?? const [])) {
        try {
          users.add(UserAccount.fromJson(Map<String, dynamic>.from(u as Map)));
        } catch (_) {}
      }
    }
    if (!users.any((u) => u.isGuest)) {
      users.insert(
        0,
        UserAccount(id: 'guest', username: 'guest', displayName: 'Guest', color: 0xFF94A3B8, isGuest: true),
      );
      save();
    }
  }

  void save() {
    Storage.writeJson(_file, {'users': users.map((u) => u.toJson()).toList()});
    notifyListeners();
  }

  UserAccount get guest => users.firstWhere((u) => u.isGuest);
  List<UserAccount> get regular => users.where((u) => !u.isGuest).toList();
  bool get hasAdmin => users.any((u) => u.isAdmin && !u.isGuest);
  UserAccount? byId(String? id) {
    for (final u in users) {
      if (u.id == id) return u;
    }
    return null;
  }

  static String _hash(String password, String salt) =>
      sha256.convert(utf8.encode('nene:$salt:$password')).toString();

  static String _salt() {
    final r = Random.secure();
    return base64Url.encode(List<int>.generate(16, (_) => r.nextInt(256)));
  }

  // the last password that verified, per account (this session only): the
  // root side needs the old one to accept a change
  final Map<String, String> _lastGood = {};

  /// The signed-in account (set by the shell): the administrator who
  /// approves new administrators on the root side.
  UserAccount? Function()? actor;

  /// (user name, password) of the signed-in administrator, if known.
  (String, String)? get _approver {
    final a = actor?.call();
    final pw = a == null ? null : _lastGood[a.id];
    if (a == null || !a.isAdmin || a.isGuest || pw == null || pw.isEmpty) return null;
    return (a.username, pw);
  }

  bool verify(UserAccount u, String password) {
    if (!u.hasPassword) return true;
    final ok = _hash(password, u.salt ?? '') == u.passwordHash;
    if (ok) {
      _lastGood[u.id] = password;
      if (u.isAdmin && !u.isGuest) AdminService.enroll(u.username, password);
    }
    return ok;
  }

  void setPassword(UserAccount u, String? password) {
    if (u.isGuest) throw AccountError('The guest account cannot have a password.');
    if (password == null || password.isEmpty) {
      u.passwordHash = null;
      u.salt = null;
    } else {
      if (password.length < 4) throw AccountError('Use at least 4 characters.');
      u.salt = _salt();
      u.passwordHash = _hash(password, u.salt!);
    }
    if (u.isAdmin) {
      AdminService.change(u.username, _lastGood[u.id] ?? '', password ?? '');
      if (password != null && password.isNotEmpty) _lastGood[u.id] = password;
    }
    save();
  }

  static final _validName = RegExp(r'^[a-z_][a-z0-9_-]{1,31}$');

  /// Why [username] can't be used, or null if it can.
  String? checkUsername(String username) {
    username = username.trim().toLowerCase();
    if (!_validName.hasMatch(username)) {
      return 'User names are 2–32 characters: a–z, 0–9, "-" or "_", starting with a letter.';
    }
    if (users.any((u) => u.username == username) || const ['root', 'webos', 'guest', 'admin'].contains(username)) {
      return 'The user name "$username" is already taken.';
    }
    return null;
  }

  /// A user name made from a display name ("Nene Yashiro" → "nene").
  String suggestUsername(String displayName) {
    var base = displayName.trim().toLowerCase().split(RegExp(r'\s+')).first.replaceAll(RegExp(r'[^a-z0-9_-]'), '');
    if (base.isEmpty || !RegExp(r'^[a-z_]').hasMatch(base)) base = 'user$base';
    if (base.length < 2) base = '${base}1';
    if (base.length > 24) base = base.substring(0, 24);
    var name = base;
    for (var i = 2; checkUsername(name) != null && i < 100; i++) {
      name = '$base$i';
    }
    return name;
  }

  UserAccount create({
    required String username,
    required String displayName,
    String? password,
    bool isAdmin = false,
    int? color,
  }) {
    username = username.trim().toLowerCase();
    if (!_validName.hasMatch(username)) {
      throw AccountError('User names are 2–32 characters: a–z, 0–9, "-" or "_", starting with a letter.');
    }
    if (users.any((u) => u.username == username) || username == 'root' || username == 'webos') {
      throw AccountError('The user name "$username" is already taken.');
    }
    final u = UserAccount(
      id: '${username}_${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}',
      username: username,
      displayName: displayName.trim().isEmpty ? username : displayName.trim(),
      color: color ?? avatarColors[users.length % avatarColors.length],
      isAdmin: isAdmin || !hasAdmin, // first real account becomes the administrator
    );
    if (password != null && password.isNotEmpty) {
      if (password.length < 4) throw AccountError('Use at least 4 characters for the password.');
      u.salt = _salt();
      u.passwordHash = _hash(password, u.salt!);
      _lastGood[u.id] = password;
      final by = _approver;
      if (u.isAdmin && by != null) {
        AdminService.grantAndEnroll(by.$1, by.$2, u.username, password);
      } else if (u.isAdmin) {
        AdminService.enroll(u.username, password); // the first administrator (set-up)
      }
    } else if (u.isAdmin && _approver != null) {
      // no password yet: approved now, enrolled when one is set and used
      final by = _approver!;
      AdminService.grant(by.$1, by.$2, u.username);
    }
    users.add(u);
    Storage.userHome(u.username);
    save();
    return u;
  }

  void remove(UserAccount u, {bool deleteFiles = true}) {
    if (u.isGuest) throw AccountError('The guest account cannot be removed. Disable it instead.');
    if (u.isAdmin && users.where((x) => x.isAdmin && !x.isGuest).length == 1 && regular.length > 1) {
      throw AccountError('Make another account an administrator before removing the last one.');
    }
    users.remove(u);
    final by = _approver;
    if (u.isAdmin && by != null) AdminService.revoke(by.$1, by.$2, u.username);
    Storage.delete('prefs/${u.id}.json');
    try {
      // their own wallpaper copies (see core/wallpaper.dart)
      for (final e in Directory('${Storage.root.path}/wallpapers').listSync()) {
        if (e is File && e.uri.pathSegments.last.startsWith('${u.id}-')) e.deleteSync();
      }
    } catch (_) {}
    if (deleteFiles) {
      try {
        final d = Directory('${Storage.home}/users/${u.username}');
        if (d.existsSync()) d.deleteSync(recursive: true);
      } catch (_) {}
    }
    save();
  }

  void setAdmin(UserAccount u, bool admin) {
    if (u.isGuest) throw AccountError('The guest account cannot be an administrator.');
    if (!admin && u.isAdmin && users.where((x) => x.isAdmin && !x.isGuest).length == 1) {
      throw AccountError('NeneOS needs at least one administrator.');
    }
    final by = _approver;
    if (by != null && admin != u.isAdmin) {
      admin ? AdminService.grant(by.$1, by.$2, u.username) : AdminService.revoke(by.$1, by.$2, u.username);
    }
    u.isAdmin = admin;
    save();
  }
}
