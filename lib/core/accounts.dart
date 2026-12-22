/// Accounts kept on this device. Every account has its own folder of files.
/// Passwords are never stored, only a salted Argon2id hash of them.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

import 'models.dart';

/// A problem to show next to a field.
class AccountError implements Exception {
  const AccountError(this.message, [this.field = '']);
  final String message;

  /// name, username, email, password or code.
  final String field;
  @override
  String toString() => message;
}

/// A salted hash, stored as text.
class Secret {
  const Secret(this.salt, this.hash);
  final List<int> salt;
  final List<int> hash;

  static final _random = Random.secure();
  static List<int> randomBytes(int n) => List.generate(n, (_) => _random.nextInt(256));

  static Future<List<int>> _derive(String text, List<int> salt) => Isolate.run(() async {
        final key = await Argon2id(memory: 19456, iterations: 2, parallelism: 1, hashLength: 32).deriveKeyFromPassword(password: text, nonce: salt);
        return key.extractBytes();
      });

  static Future<Secret> of(String text) async {
    final salt = randomBytes(16);
    return Secret(salt, await _derive(text, salt));
  }

  Future<bool> matches(String text) async {
    final other = await _derive(text, salt);
    // Always looks at every byte, so the time taken tells nothing.
    var different = other.length ^ hash.length;
    for (var i = 0; i < min(other.length, hash.length); i++) {
      different |= other[i] ^ hash[i];
    }
    return different == 0;
  }

  Map<String, dynamic> toJson() => {'salt': base64Encode(salt), 'hash': base64Encode(hash)};
  factory Secret.fromJson(dynamic j) => Secret(base64Decode('${(j as Map)['salt']}'), base64Decode('${j['hash']}'));
}

class Account {
  Account({required this.id, required this.folder, required this.name, required this.username, required this.email, required this.password, required this.recovery, required this.created});
  final String id;

  /// Where its files are, below the folder of the app.
  final String folder;
  String name;
  String username;
  String email;
  Secret password;
  Secret recovery;
  final DateTime created;

  int fails = 0;
  DateTime? blockedUntil;

  Map<String, dynamic> toJson() => {
        'id': id,
        'folder': folder,
        'name': name,
        'username': username,
        'email': email,
        'password': password.toJson(),
        'recovery': recovery.toJson(),
        'created': created.toUtc().toIso8601String(),
        if (fails > 0) 'fails': fails,
        if (blockedUntil != null) 'blockedUntil': blockedUntil!.toUtc().toIso8601String(),
      };
  factory Account.fromJson(Map<String, dynamic> j) => Account(
        id: '${j['id']}',
        folder: '${j['folder']}',
        name: '${j['name']}',
        username: '${j['username']}',
        email: '${j['email'] ?? ''}',
        password: Secret.fromJson(j['password']),
        recovery: Secret.fromJson(j['recovery']),
        created: DateTime.tryParse('${j['created']}')?.toLocal() ?? DateTime.now(),
      )
        ..fails = (j['fails'] as num?)?.toInt() ?? 0
        ..blockedUntil = DateTime.tryParse('${j['blockedUntil']}')?.toLocal();
}

class AccountStore extends ChangeNotifier {
  AccountStore._(this.root);
  final Directory root;
  final List<Account> accounts = [];
  Account? _current;

  /// Who is signed in, or null.
  Account? get current => _current;

  static const passwordLength = 8;
  static const maxFails = 5;
  static const blockTime = Duration(seconds: 30);

  /// Throws when the list of accounts cannot be read: starting again without
  /// it would open the files of the first account to anyone.
  static Future<AccountStore> open(Directory root) async {
    final s = AccountStore._(root);
    final f = File('${root.path}/accounts.json');
    if (await f.exists()) {
      final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      for (final a in j['accounts'] as List) {
        s.accounts.add(Account.fromJson(Map<String, dynamic>.from(a as Map)));
      }
      s._current = s.accounts.where((a) => a.id == j['current']).firstOrNull;
    }
    return s;
  }

  Directory folderOf(Account a) => Directory('${root.path}/${a.folder}');

  Future<void> _save() async {
    await root.create(recursive: true);
    final f = File('${root.path}/accounts.json'), tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode({'accounts': [for (final a in accounts) a.toJson()], 'current': _current?.id}), flush: true);
    await tmp.rename(f.path);
  }

  static const _letters = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'; // None that look alike.
  static String _newCode() {
    final r = Random.secure();
    return [for (var g = 0; g < 5; g++) [for (var i = 0; i < 4; i++) _letters[r.nextInt(_letters.length)]].join()].join('-');
  }

  static String _plainCode(String s) => s.toUpperCase().replaceAll(RegExp('[^A-Z0-9]'), '');

  void _checkProfile(String name, String username, String email, {Account? self}) {
    if (name.isEmpty) throw const AccountError('Enter your name', 'name');
    if (!RegExp(r'^[A-Za-z0-9._-]{3,30}$').hasMatch(username)) {
      throw const AccountError('Use 3 to 30 letters, numbers, dots, dashes or underscores', 'username');
    }
    if (email.isNotEmpty && !RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email)) throw const AccountError('Check this email address', 'email');
    final others = accounts.where((a) => a != self);
    if (others.any((a) => a.username.toLowerCase() == username.toLowerCase())) throw const AccountError('This username is taken', 'username');
    if (email.isNotEmpty && others.any((a) => a.email.toLowerCase() == email.toLowerCase())) throw const AccountError('This email already has an account', 'email');
  }

  static void _checkPassword(String password, String username) {
    if (password.length < passwordLength) throw const AccountError('Use at least $passwordLength characters', 'password');
    if (password.toLowerCase() == username.toLowerCase()) throw const AccountError('Use something other than your username', 'password');
  }

  /// Creates an account without signing in. The first one takes over the files
  /// that are already here. The recovery code is only ever available now.
  Future<({Account account, String code})> signUp({required String name, required String username, String email = '', required String password}) async {
    name = name.trim();
    username = username.trim();
    email = email.trim();
    _checkProfile(name, username, email);
    _checkPassword(password, username);
    final code = _newCode();
    final secret = await Secret.of(password), recovery = await Secret.of(_plainCode(code));
    // Another sign-up may have finished while this one was being prepared.
    _checkProfile(name, username, email);
    final id = newId();
    final a = Account(
        id: id, folder: accounts.isEmpty ? 'workspace' : 'accounts/$id', name: name, username: username, email: email, password: secret, recovery: recovery, created: DateTime.now());
    accounts.add(a);
    try {
      await _save();
    } catch (_) {
      accounts.remove(a);
      rethrow;
    }
    return (account: a, code: code);
  }

  Account? _find(String login) {
    final s = login.trim().toLowerCase();
    return s.isEmpty ? null : accounts.where((a) => a.username.toLowerCase() == s || a.email.toLowerCase() == s).firstOrNull;
  }

  static final _nobody = Secret(List.filled(16, 0), List.filled(32, 0));

  /// Checks a secret and slows down guessing.
  Future<void> _verify(Account? a, Secret secret, String text, AccountError wrong) async {
    final until = a?.blockedUntil;
    if (until != null && until.isAfter(DateTime.now())) {
      throw AccountError('Too many tries. Wait ${until.difference(DateTime.now()).inSeconds + 1} seconds.', wrong.field);
    }
    final ok = await secret.matches(text) && a != null;
    if (a == null) throw wrong;
    if (!ok) {
      if (++a.fails >= maxFails) a.blockedUntil = DateTime.now().add(blockTime);
      await _save();
      throw wrong;
    }
    if (a.fails > 0) {
      a
        ..fails = 0
        ..blockedUntil = null;
      await _save();
    }
  }

  Future<Account> signIn(String login, String password) async {
    final a = _find(login);
    await _verify(a, a?.password ?? _nobody, password, const AccountError('The username or password is not right', 'password'));
    await enter(a!);
    return a;
  }

  /// Opens an account whose password was just checked or created.
  Future<void> enter(Account a) async {
    _current = a;
    await _save();
    notifyListeners();
  }

  Future<void> signOut() async {
    _current = null;
    await _save();
    notifyListeners();
  }

  Future<void> updateProfile(Account a, {String? name, String? username, String? email}) async {
    final n = (name ?? a.name).trim(), u = (username ?? a.username).trim(), e = (email ?? a.email).trim();
    _checkProfile(n, u, e, self: a);
    a
      ..name = n
      ..username = u
      ..email = e;
    await _save();
    notifyListeners();
  }

  Future<void> checkPassword(Account a, String password) => _verify(a, a.password, password, const AccountError('The password is not right', 'password'));

  Future<void> changePassword(Account a, String old, String next) async {
    await checkPassword(a, old);
    _checkPassword(next, a.username);
    a.password = await Secret.of(next);
    await _save();
  }

  /// Replaces the recovery code; the old one stops working.
  Future<String> newRecoveryCode(Account a, String password) async {
    await checkPassword(a, password);
    return _replaceCode(a);
  }

  Future<String> _replaceCode(Account a) async {
    final code = _newCode();
    a.recovery = await Secret.of(_plainCode(code));
    await _save();
    return code;
  }

  /// Sets a new password with the recovery code, and gives the next code.
  Future<({Account account, String code})> resetPassword(String login, String code, String next) async {
    final a = _find(login);
    _checkPassword(next, a?.username ?? login.trim());
    await _verify(a, a?.recovery ?? _nobody, _plainCode(code), const AccountError('The username or recovery code is not right', 'code'));
    a!.password = await Secret.of(next);
    return (account: a, code: await _replaceCode(a));
  }

  /// Deletes an account and all of its files.
  Future<void> delete(Account a, String password) async {
    await checkPassword(a, password);
    // Files first: if this stops halfway, nobody else can end up with them.
    final d = folderOf(a);
    if (await d.exists()) await d.delete(recursive: true);
    accounts.remove(a);
    if (_current == a) _current = null;
    await _save();
    notifyListeners();
  }
}
