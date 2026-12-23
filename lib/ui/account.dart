/// Sign up, sign in and account settings.
library;

import 'package:flutter/services.dart';

import '../core/accounts.dart';
import '../core/models.dart';
import 'kit.dart';

class AccountScope extends InheritedNotifier<AccountStore> {
  const AccountScope({super.key, required AccountStore accounts, required super.child}) : super(notifier: accounts);

  /// Null where the app runs without accounts, as in some tests.
  static AccountStore? maybeOf(BuildContext c) => c.dependOnInheritedWidgetOfExactType<AccountScope>()?.notifier;
}

enum _Mode { signIn, signUp, reset }

/// Shown while nobody is signed in.
class AuthPage extends StatefulWidget {
  const AuthPage({super.key, required this.accounts, this.oldName = '', this.hasFiles = false});
  final AccountStore accounts;

  /// Name set before there were accounts.
  final String oldName;

  /// There are files from before there were accounts.
  final bool hasFiles;
  @override
  State<AuthPage> createState() => _AuthPageState();
}

class _AuthPageState extends State<AuthPage> {
  late _Mode _mode = widget.accounts.accounts.isEmpty ? _Mode.signUp : _Mode.signIn;
  late final _name = TextEditingController(text: widget.oldName);
  final _username = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _repeat = TextEditingController();
  final _code = TextEditingController();
  AccountError? _error;
  bool _busy = false;
  bool _show = false;

  @override
  void dispose() {
    for (final c in [_name, _username, _email, _password, _repeat, _code]) {
      c.dispose();
    }
    super.dispose();
  }

  void _go(_Mode m) => setState(() {
    _mode = m;
    _error = null;
    _show = false;
    if (m == _Mode.signUp) _username.clear();
    _password.clear();
    _repeat.clear();
    _code.clear();
  });

  Future<void> _submit() async {
    if (_busy) return;
    if (_mode != _Mode.signIn && _password.text != _repeat.text) {
      return setState(() => _error = const AccountError('The passwords are not the same', 'repeat'));
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_mode == _Mode.signIn) {
        await widget.accounts.signIn(_username.text, _password.text);
        TextInput.finishAutofillContext();
        return;
      }
      final r = _mode == _Mode.signUp
          ? await widget.accounts.signUp(name: _name.text, username: _username.text, email: _email.text, password: _password.text)
          : await widget.accounts.resetPassword(_username.text, _code.text, _password.text);
      TextInput.finishAutofillContext();
      if (!mounted) return;
      await showRecoveryCode(context, r.code);
      await widget.accounts.enter(r.account);
    } on AccountError catch (e) {
      if (mounted) setState(() => _error = e);
    } catch (_) {
      if (mounted) setState(() => _error = const AccountError('That did not work. Check that this device has free space, then try again.'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// A field with its label above it.
  Widget _field(
    String id,
    TextEditingController c,
    String label, {
    String hint = '',
    String? note,
    IconData? icon,
    List<String> hints = const [],
    bool secret = false,
    TextInputType? type,
    bool first = false,
    bool last = false,
  }) {
    OutlineInputBorder edge(Color color, [double width = 1]) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: color, width: width),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The field itself carries the label for screen readers.
          ExcludeSemantics(
            child: Row(
              children: [
                Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                if (note != null)
                  Expanded(
                    child: Text(
                      note,
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: context.colors.onSurfaceVariant),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 5),
          Semantics(
            label: note == null ? label : '$label, $note',
            child: TextField(
              key: ValueKey(id),
              controller: c,
              enabled: !_busy,
              autofocus: first && isDesktop,
              obscureText: secret && !_show,
              autocorrect: false,
              enableSuggestions: !secret,
              keyboardType: type,
              textCapitalization: id == 'name'
                  ? TextCapitalization.words
                  : id == 'code'
                  ? TextCapitalization.characters
                  : TextCapitalization.none,
              autofillHints: hints,
              textInputAction: last ? TextInputAction.done : TextInputAction.next,
              onSubmitted: last ? (_) => _submit() : null,
              decoration: InputDecoration(
                hintText: hint,
                hintStyle: TextStyle(color: context.colors.onSurfaceVariant.withValues(alpha: 0.75), fontWeight: FontWeight.w400),
                filled: true,
                fillColor: context.colors.surface,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                enabledBorder: edge(context.colors.outline.withValues(alpha: 0.6)),
                disabledBorder: edge(context.colors.outlineVariant),
                focusedBorder: edge(context.colors.primary, 1.6),
                errorBorder: edge(context.colors.error),
                focusedErrorBorder: edge(context.colors.error, 1.6),
                prefixIconConstraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                prefixIcon: Icon(icon, size: 18, color: context.colors.onSurfaceVariant),
                errorText: _error?.field == id ? _error!.message : null,
                errorMaxLines: 3,
                suffixIcon: secret
                    ? IconButton(
                        tooltip: _show ? 'Hide password' : 'Show password',
                        color: context.colors.onSurfaceVariant,
                        visualDensity: VisualDensity.compact,
                        icon: Icon(_show ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 18),
                        onPressed: () => setState(() => _show = !_show),
                      )
                    : null,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Two fields side by side, when there is room for them.
  Widget _pair(bool pair, Widget a, Widget b) => pair
      ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: a), const SizedBox(width: 12), Expanded(child: b)])
      : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [a, b]);

  Widget _form({required bool logo, bool pair = false}) {
    final accounts = widget.accounts.accounts;
    final (title, text, action) = switch (_mode) {
      _Mode.signIn => ('Welcome back', 'Sign in to pick up your work where you left it.', 'Sign in'),
      _Mode.signUp => ('Create your account', 'One account for your documents, spreadsheets and presentations.', 'Create account'),
      _Mode.reset => ('Reset your password', 'Use the recovery code you saved when you created your account.', 'Set new password'),
    };
    final fresh = _mode != _Mode.signIn;
    final claims = _mode == _Mode.signUp && widget.hasFiles && accounts.isEmpty;
    Widget link(String question, String label, _Mode to) => Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(question, style: TextStyle(color: context.colors.onSurfaceVariant)),
        TextButton(
          onPressed: _busy ? null : () => _go(to),
          child: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
        ),
      ],
    );
    return Reveal(
      key: ValueKey(_mode),
      distance: 10,
      child: AutofillGroup(
      // Going to another form starts with empty fields.
      key: ValueKey(_mode),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (logo) ...[const _Logo(), const SizedBox(height: 20)],
          Text(title, style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 4),
          Text(text, style: TextStyle(fontSize: 13.5, height: 1.4, color: context.colors.onSurfaceVariant)),
          const SizedBox(height: 18),
          if (claims)
            Container(
              margin: const EdgeInsets.only(bottom: 20),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: context.colors.primaryContainer, borderRadius: BorderRadius.circular(Brand.smallRadius)),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.folder_copy_outlined, size: 20, color: context.colors.primary),
                  const SizedBox(width: 12),
                  const Expanded(child: Text('The files already on this device will move into this account.', style: TextStyle(height: 1.4))),
                ],
              ),
            ),
          if (_mode == _Mode.signUp)
            _pair(
              pair,
              _field('name', _name, 'Full name', hint: 'Asha Kumar', note: 'In version history', icon: Icons.person_outline_rounded, hints: const [AutofillHints.name], first: true),
              _field('username', _username, 'Username', hint: 'asha.kumar', icon: Icons.alternate_email_rounded, hints: const [AutofillHints.newUsername]),
            )
          else
            _field(
              'username',
              _username,
              'Username or email',
              hint: 'Enter your username or email',
              icon: Icons.alternate_email_rounded,
              hints: const [AutofillHints.username],
              first: true,
            ),
          if (_mode == _Mode.signUp)
            _field('email', _email, 'Email', hint: 'you@example.com', note: 'Optional', icon: Icons.mail_outline_rounded, type: TextInputType.emailAddress, hints: const [AutofillHints.email]),
          if (_mode == _Mode.reset) _field('code', _code, 'Recovery code', hint: 'XXXX-XXXX-XXXX-XXXX-XXXX', icon: Icons.key_rounded),
          if (fresh)
            _pair(
              pair,
              _field(
                'password',
                _password,
                _mode == _Mode.reset ? 'New password' : 'Password',
                hint: 'Choose a password',
                note: '${AccountStore.passwordLength}+ characters',
                icon: Icons.lock_outline_rounded,
                secret: true,
                hints: const [AutofillHints.newPassword],
              ),
              _field('repeat', _repeat, 'Repeat password', hint: 'Type it again', icon: Icons.lock_outline_rounded, secret: true, last: true, hints: const [AutofillHints.newPassword]),
            )
          else
            _field('password', _password, 'Password', hint: 'Enter your password', icon: Icons.lock_outline_rounded, secret: true, last: true, hints: const [AutofillHints.password]),
          if (_mode == _Mode.signIn)
            Align(
              alignment: Alignment.centerRight,
              child: Transform.translate(
                offset: const Offset(12, -10),
                child: TextButton(onPressed: _busy ? null : () => _go(_Mode.reset), child: const Text('Forgot password?')),
              ),
            ),
          if (_error != null && _error!.field.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(_error!.message, style: const TextStyle(color: Brand.danger)),
            ),
          const SizedBox(height: 4),
          FilledButton(
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(46),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Brand.smallRadius)),
            ),
            onPressed: _busy ? null : _submit,
            child: _busy ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.5)) : Text(action, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
          ),
          const SizedBox(height: 8),
          if (_mode == _Mode.signIn)
            link('New to Document?', 'Create an account', _Mode.signUp)
          else if (_mode == _Mode.reset)
            link('Remembered it?', 'Back to sign in', _Mode.signIn)
          else if (accounts.isNotEmpty)
            link('Already have an account?', 'Sign in', _Mode.signIn),
        ],
      ),
    ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final wide = box.maxWidth >= 900;
      // A card on tablets and computers; the whole screen on phones.
      final card = box.maxWidth >= 600;
      final fields = _form(logo: !wide, pair: card);
      final boxed = ConstrainedBox(
        constraints: BoxConstraints(maxWidth: card ? 500 : 420),
        child: card ? Panel(padding: const EdgeInsets.fromLTRB(28, 26, 28, 18), child: fields) : fields,
      );
      final pad = EdgeInsets.symmetric(horizontal: card ? 32 : 20, vertical: 16);
      // The form stays still. Only a screen too short for it, such as a
      // phone with the keyboard open, lets it scroll, so no field is hidden.
      final form = LayoutBuilder(
        builder: (context, area) => area.maxHeight >= (card ? 600 : 700)
            ? Center(child: Padding(padding: pad, child: boxed))
            : Center(child: SingleChildScrollView(padding: pad, child: boxed)),
      );
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: AppBackground(
          child: wide
              ? Row(
                  children: [
                    const Expanded(flex: 5, child: _Intro()),
                    Expanded(flex: 6, child: SafeArea(left: false, child: form)),
                  ],
                )
              : SafeArea(child: form),
        ),
      );
    },
  );
}

class _Logo extends StatelessWidget {
  const _Logo();
  @override
  Widget build(BuildContext context) => const Row(
    children: [
      AppLogo(),
      SizedBox(width: 12),
      Text('Document', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
    ],
  );
}

/// What the app is for, beside the form on wide screens.
class _Intro extends StatelessWidget {
  const _Intro();

  static const _about = {
    FileKind.document: ('Documents', 'Write reports, letters and notes, and export them to Word or PDF.'),
    FileKind.spreadsheet: ('Spreadsheets', 'Work with formulas and charts, and open Excel files.'),
    FileKind.presentation: ('Presentations', 'Build slides and present them from any screen.'),
  };

  @override
  Widget build(BuildContext context) {
    final muted = TextStyle(fontSize: 14.5, height: 1.5, color: Colors.white.withValues(alpha: 0.78));
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF053F50), Color(0xFF07708C), Color(0xFF22A9CA)]),
      ),
      child: Stack(children: [
        // Drawings of files in white, drifting behind the words.
        const Positioned.fill(child: Scenery(onColor: true, cell: 280)),
        Positioned.fill(child: SafeArea(
        right: false,
        child: LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: box.maxHeight),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: box.maxWidth < 480 ? 36 : 56, vertical: 40),
                child: DefaultTextStyle.merge(
                  style: const TextStyle(color: Colors.white),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const _Logo(),
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 40),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 440),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Reveal(
                                child: Text('All your work,\nin one place', style: TextStyle(fontSize: 42, height: 1.12, fontWeight: FontWeight.w800, letterSpacing: -1.2)),
                              ),
                              const SizedBox(height: 14),
                              Reveal(
                                order: 1,
                                child: Text('Create, edit and present without switching apps. Every change is saved, so you can always go back to an earlier version.', style: muted.copyWith(fontSize: 16)),
                              ),
                              const SizedBox(height: 36),
                              for (final (i, e) in _about.entries.indexed)
                                Reveal(order: i + 2, child: Padding(
                                  padding: const EdgeInsets.only(bottom: 22),
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Container(
                                        width: 46,
                                        height: 46,
                                        decoration: BoxDecoration(
                                          color: Colors.white.withValues(alpha: 0.12),
                                          borderRadius: BorderRadius.circular(14),
                                          border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
                                        ),
                                        child: Icon(Brand.icon(e.key), color: Colors.white, size: 24),
                                      ),
                                      const SizedBox(width: 16),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(e.value.$1, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                                            const SizedBox(height: 2),
                                            Text(e.value.$2, style: muted),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                )),
                            ],
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          Icon(Icons.devices_rounded, size: 18, color: Colors.white.withValues(alpha: 0.78)),
                          const SizedBox(width: 10),
                          Expanded(child: Text('Your account and files stay on this device.', style: muted.copyWith(fontSize: 13.5))),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        )),
      ]),
    );
  }
}

/// Shows a recovery code the only time it can be seen.
Future<void> showRecoveryCode(BuildContext context, String code) => popDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (c) => PopScope(
    canPop: false,
    child: AlertDialog(
      backgroundColor: c.colors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Text('Save your recovery code', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('If you forget your password, this code is the only way back to your files. Keep it somewhere safe. It is not shown again.'),
            const SizedBox(height: 16),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: c.colors.surfaceContainerHighest, borderRadius: BorderRadius.circular(12)),
              child: SelectableText(
                code,
                key: const ValueKey('recovery code'),
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600, letterSpacing: 1),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Clipboard.setData(ClipboardData(text: code)),
          child: const Text('Copy'),
        ),
        FilledButton(onPressed: () => Navigator.pop(c), child: const Text('I have saved it')),
      ],
    ),
  ),
);

/// The part of the settings about the person who is signed in.
class AccountSettings extends StatelessWidget {
  const AccountSettings({super.key, required this.accounts});
  final AccountStore accounts;

  /// Runs a change and says what went wrong, if anything.
  Future<bool> _try(BuildContext context, Future<void> Function() job) async {
    try {
      await job();
      return true;
    } on AccountError catch (e) {
      if (context.mounted) context.toast(e.message);
    } catch (_) {
      if (context.mounted) context.toast('That did not work. Try again.');
    }
    return false;
  }

  Future<void> _edit(BuildContext context, String title, String now, Future<void> Function(String) save) async {
    final v = await askText(context, title, initial: now);
    if (v != null && context.mounted) await _try(context, () => save(v));
  }

  Future<void> _password(BuildContext context, Account a) async {
    final old = await askText(context, 'Current password', action: 'Next', obscure: true);
    if (old == null || !context.mounted) return;
    if (!await _try(context, () => accounts.checkPassword(a, old)) || !context.mounted) return;
    final next = await askText(context, 'New password', hint: 'At least ${AccountStore.passwordLength} characters', action: 'Next', obscure: true);
    if (next == null || !context.mounted) return;
    final again = await askText(context, 'Repeat new password', action: 'Change', obscure: true);
    if (again == null || !context.mounted) return;
    if (next != again) return context.toast('The passwords are not the same');
    if (await _try(context, () => accounts.changePassword(a, old, next)) && context.mounted) context.toast('Password changed');
  }

  Future<void> _code(BuildContext context, Account a) async {
    final p = await askText(context, 'Enter your password', action: 'Next', obscure: true);
    if (p == null || !context.mounted) return;
    String? code;
    await _try(context, () async => code = await accounts.newRecoveryCode(a, p));
    if (code != null && context.mounted) await showRecoveryCode(context, code!);
  }

  Future<void> _delete(BuildContext context, Account a) async {
    final store = StoreScope.read(context);
    final n = store.files.length;
    final sure = await confirm(context, 'Delete this account?',
        '$n ${n == 1 ? 'file' : 'files'}, with all version history, will be deleted from this device. This cannot be undone. Make a backup first if you want to keep them.', 'Continue');
    if (!sure) return;
    if (!context.mounted) return;
    final p = await askText(context, 'Enter your password to delete the account', action: 'Delete account', obscure: true);
    if (p == null || !context.mounted) return;
    await _try(context, () async {
      await store.flush();
      await accounts.delete(a, p);
    });
  }

  @override
  Widget build(BuildContext context) {
    final a = accounts.current;
    if (a == null) return const SizedBox.shrink();
    final store = StoreScope.read(context);
    return Panel(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.person_outline_rounded),
            title: const Text('Your name'),
            subtitle: Text(a.name),
            onTap: () => _edit(context, 'Your name', a.name, (v) async {
              await accounts.updateProfile(a, name: v);
              store.userName = a.name;
              await store.saveIndex();
            }),
          ),
          ListTile(
            leading: const Icon(Icons.alternate_email_rounded),
            title: const Text('Username'),
            subtitle: Text(a.username),
            onTap: () => _edit(context, 'Username', a.username, (v) => accounts.updateProfile(a, username: v)),
          ),
          ListTile(
            leading: const Icon(Icons.mail_outline_rounded),
            title: const Text('Email'),
            subtitle: Text(a.email.isEmpty ? 'Not set' : a.email),
            onTap: () => _edit(context, 'Email', a.email, (v) => accounts.updateProfile(a, email: v)),
          ),
          ListTile(leading: const Icon(Icons.event_outlined), title: const Text('Account created'), subtitle: Text(dateText(a.created))),
          ListTile(leading: const Icon(Icons.password_rounded), title: const Text('Change password'), onTap: () => _password(context, a)),
          ListTile(leading: const Icon(Icons.key_rounded), title: const Text('New recovery code'), subtitle: const Text('Replaces the one you have'), onTap: () => _code(context, a)),
          ListTile(
            leading: const Icon(Icons.logout_rounded),
            title: const Text('Sign out'),
            onTap: () => _try(context, () async {
              await store.flush();
              await accounts.signOut();
            }),
          ),
          ListTile(
            leading: const Icon(Icons.delete_forever_outlined, color: Brand.danger),
            title: const Text('Delete account', style: TextStyle(color: Brand.danger)),
            onTap: () => _delete(context, a),
          ),
        ],
      ),
    );
  }
}
