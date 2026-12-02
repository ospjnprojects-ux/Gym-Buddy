/// Settings > Privacy and backup > 'Delete my account' (Google Play account
/// deletion rule).
///
/// - Signed in to a GymBuddy server: the server deletes the account and
///   everything tied to it (POST /api/me/delete-account, password + the typed
///   word DELETE), then this phone is erased.
/// - 'Use without a server' (phone-only profile of the Google Play build):
///   there is no account anywhere, so the same entry becomes 'Delete all data
///   on this phone'.
///
/// Erasing this phone asks Android to clear Gym Buddy's data (the same as
/// Settings > Apps > Gym Buddy > Storage > Clear storage); Android then
/// closes the app and it opens fresh at the login page. Where that is not
/// available, the app erases its database, settings, secure storage and
/// files itself and shows the login page.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'auth.dart';
import 'db.dart';
import 'server_target.dart' show looksUnreachable;

/// The word the user types (and the server checks).
const deleteWord = 'DELETE';

/// How erasing this phone ended.
enum EraseOutcome {
  /// Android is clearing the app's data and closes the app now.
  closing,

  /// Erased by the app itself; the login page comes next.
  erased,

  /// Erased by the app itself, but something could not be removed.
  partly,
}

class LocalWipe {
  LocalWipe._();

  static const channel = MethodChannel('gymbuddy/account');

  /// Everything Gym Buddy keeps on this phone. On Android: the system clears
  /// the app's data and stops the app ([EraseOutcome.closing]). Otherwise
  /// (tests, or the system call failed): the app deletes its database,
  /// settings, secure storage and files itself.
  static Future<EraseOutcome> eraseThisPhone() async {
    try {
      if (await channel.invokeMethod<bool>('clearAppData') == true) return EraseOutcome.closing;
    } on MissingPluginException {
      // not Android (tests, desktop): erase in Dart below
    } on PlatformException {
      // the system refused: erase in Dart below
    }
    return eraseInApp();
  }

  /// The in-app erase. Every step runs even when an earlier one fails.
  static Future<EraseOutcome> eraseInApp() async {
    var ok = true;
    Future<void> step(Future<void> Function() f) async {
      try {
        await f();
      } catch (_) {
        ok = false;
      }
    }

    await step(() => NotesDb.instance.closeAndDelete());
    await step(() async => (await SharedPreferences.getInstance()).clear());
    await step(() => const FlutterSecureStorage().deleteAll());
    for (final dir in [getApplicationDocumentsDirectory, getApplicationSupportDirectory]) {
      await step(() async {
        final d = await dir();
        if (!d.existsSync()) return;
        for (final e in d.listSync()) {
          await e.delete(recursive: true);
        }
      });
    }
    return ok ? EraseOutcome.erased : EraseOutcome.partly;
  }
}

/// Plain text for a failed server deletion.
String deleteAccountError(Object e) {
  if (e is ApiError) return e.message;
  if (looksUnreachable(e)) {
    return 'Could not reach your server, or its answer got lost. Check that you are connected '
        'and try again. If the account was deleted already, the next try says so.';
  }
  return 'Could not delete the account: $e';
}

enum _Stage { idle, server, erasing, closing, done }

class DeleteAccountScreen extends StatefulWidget {
  const DeleteAccountScreen({super.key, this.deleteOnServer, this.erase, this.localOnly});

  /// Replaceable in tests; defaults to [Api.deleteAccount].
  final Future<AccountDeleteResult> Function(String password)? deleteOnServer;

  /// Replaceable in tests; defaults to [LocalWipe.eraseThisPhone].
  final Future<EraseOutcome> Function()? erase;

  /// Tests; defaults to [Session.localOnly] (the 'Use without a server' profile).
  final bool? localOnly;

  @override
  State<DeleteAccountScreen> createState() => _DeleteAccountScreenState();
}

class _DeleteAccountScreenState extends State<DeleteAccountScreen> {
  final _word = TextEditingController();
  final _password = TextEditingController();
  bool _hide = true;
  _Stage _stage = _Stage.idle;
  String? _error;
  bool _offerErase = false;

  bool get _local => widget.localOnly ?? Session.localOnly;
  bool get _busy => _stage != _Stage.idle;
  bool get _wordOk => _word.text.trim().toUpperCase() == deleteWord;
  bool get _ready => _wordOk && (_local || _password.text.isNotEmpty) && !_busy;

  @override
  void initState() {
    super.initState();
    _word.addListener(_changed);
    _password.addListener(_changed);
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    _word.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_ready) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _error = null;
      _offerErase = false;
    });
    if (_local) return _erase(deletedOnServer: false);
    setState(() => _stage = _Stage.server);
    try {
      await (widget.deleteOnServer ?? Api.deleteAccount)(_password.text);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _stage = _Stage.idle;
        _error = deleteAccountError(e);
        _offerErase = e is ApiError && e.code == 'gone';
      });
      return;
    }
    _password.clear();
    await _erase(deletedOnServer: true);
  }

  Future<void> _erase({required bool deletedOnServer}) async {
    if (!mounted) return;
    setState(() => _stage = _Stage.erasing);
    final outcome = await (widget.erase ?? LocalWipe.eraseThisPhone)();
    if (!mounted) return;
    if (outcome == EraseOutcome.closing) {
      setState(() => _stage = _Stage.closing);
      return; // Android stops the app now
    }
    final first = deletedOnServer ? 'Your account was deleted and this phone was erased.' : 'This phone was erased.';
    setState(() => _stage = _Stage.done); // the login page replaces this screen next
    await Session.endAfterErase(
      outcome == EraseOutcome.erased
          ? first
          : '$first Some files could not be removed: to be sure, open Android Settings > Apps > '
                'Gym Buddy > Storage > Clear storage.',
    );
  }

  String get _progressText => switch (_stage) {
    _Stage.server => 'Deleting your account on the server...',
    _Stage.erasing => _local ? 'Erasing this phone...' : 'Account deleted. Erasing this phone...',
    _Stage.closing => 'Done. Gym Buddy closes now; when you open it again it starts fresh.',
    _Stage.done => 'Done.',
    _Stage.idle => '',
  };

  Widget _bullets(BuildContext context, String title, List<String> lines, {Key? key}) {
    final t = Theme.of(context).textTheme;
    return Padding(
      key: key,
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: t.titleSmall),
          const SizedBox(height: 4),
          for (final l in lines)
            Padding(
              padding: const EdgeInsets.only(left: 4, top: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('•  '),
                  Expanded(child: Text(l, style: t.bodyMedium)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final title = _local ? 'Delete all data on this phone' : 'Delete my account';
    return PopScope(
      canPop: !_busy || _stage == _Stage.done,
      child: Scaffold(
        appBar: AppBar(title: Text(title)),
        body: ListView(
          key: const ValueKey('delete-account-list'),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            if (_local) ...[
              Text(
                'You use Gym Buddy without a server, so there is no account anywhere: everything lives on '
                'this phone. This erases all of it. It cannot be undone.',
                key: const ValueKey('delete-intro'),
                style: t.bodyLarge,
              ),
              _bullets(context, 'Erased from this phone', const [
                'Workouts, sessions, notes, day marks and your food diary',
                'Check-in photos, voice notes and videos',
                'Gyms, machines, exercises, NFC tags, reminders and settings',
              ]),
              _bullets(context, 'Good to know', const [
                'This is the same as Android Settings > Apps > Gym Buddy > Storage > Clear storage.',
                'Gym Buddy closes afterwards and starts fresh when you open it again.',
              ]),
            ] else ...[
              Text(
                'This deletes your account on your GymBuddy server for good, and then erases Gym Buddy '
                'on this phone. It cannot be undone.',
                key: const ValueKey('delete-intro'),
                style: t.bodyLarge,
              ),
              _bullets(context, 'Deleted from your server', const [
                'Your account: username, password and every phone signed in to it',
                'Everything you synced: workouts, sessions, notes, locations, machines, exercises, day marks '
                    'and your food diary',
                'Your feedback and voice notes, problem reports from your phones and your food name answers',
                'Your encrypted backup and its PIN recovery',
                'The same data inside the server\'s own backup copies',
              ], key: const ValueKey('delete-server-list')),
              _bullets(context, 'Erased on this phone', const [
                'Everything Gym Buddy keeps here, including the backup key. Gym Buddy closes afterwards '
                    'and starts fresh at the login page.',
              ]),
              _bullets(context, 'Not deleted', const [
                'Products and label photos you shared: they are stored without your name, so nobody can '
                    'tell they came from you.',
                'Your server belongs to whoever runs it (often you). If someone else runs it, they can also '
                    'delete your account for you.',
              ], key: const ValueKey('delete-kept-list')),
            ],
            const SizedBox(height: 20),
            TextField(
              key: const ValueKey('delete-word'),
              controller: _word,
              enabled: !_busy,
              textCapitalization: TextCapitalization.characters,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: 'Type DELETE to confirm',
                border: OutlineInputBorder(),
              ),
            ),
            if (!_local) ...[
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('delete-password'),
                controller: _password,
                enabled: !_busy,
                obscureText: _hide,
                autocorrect: false,
                enableSuggestions: false,
                autofillHints: const [AutofillHints.password],
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  labelText: 'Your password',
                  helperText: 'The password of ${Session.user?.username ?? 'your account'} on your server',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    tooltip: _hide ? 'Show password' : 'Hide password',
                    icon: Icon(_hide ? Icons.visibility : Icons.visibility_off),
                    onPressed: () => setState(() => _hide = !_hide),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 20),
            if (_busy) ...[
              LinearProgressIndicator(
                key: const ValueKey('delete-progress'),
                value: _stage == _Stage.closing || _stage == _Stage.done ? 1 : null,
              ),
              const SizedBox(height: 8),
              Text(_progressText, key: const ValueKey('delete-progress-text'), style: t.bodyMedium),
              const SizedBox(height: 12),
            ],
            if (_error != null) ...[
              Text(
                _error!,
                key: const ValueKey('delete-error'),
                style: t.bodyMedium?.copyWith(color: cs.error, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 12),
            ],
            FilledButton.icon(
              key: const ValueKey('delete-confirm'),
              style: FilledButton.styleFrom(
                backgroundColor: cs.error,
                foregroundColor: cs.onError,
                minimumSize: const Size.fromHeight(52),
              ),
              onPressed: _ready ? _submit : null,
              icon: const Icon(Icons.delete_forever),
              label: Text(title),
            ),
            if (_offerErase && !_busy) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const ValueKey('delete-erase-anyway'),
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                onPressed: () => _erase(deletedOnServer: false),
                icon: const Icon(Icons.phonelink_erase),
                label: const Text('Erase this phone anyway'),
              ),
            ],
            const SizedBox(height: 8),
            Text(
              _local
                  ? 'Nothing is sent anywhere.'
                  : 'Without the app: ask the person who runs your server, or see the Gym Buddy '
                        'account deletion page.',
              style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

/// The Settings row (Privacy and backup): 'Delete my account', or 'Delete all
/// data on this phone' for the phone-only profile.
class DeleteAccountEntry extends StatelessWidget {
  const DeleteAccountEntry({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final local = Session.localOnly;
    return Card(
      key: const ValueKey('settings-delete-account'),
      margin: const EdgeInsets.only(top: 8),
      child: ListTile(
        minTileHeight: 64,
        leading: Icon(Icons.person_remove_outlined, color: cs.error),
        title: Text(local ? 'Delete all data on this phone' : 'Delete my account'),
        subtitle: Text(
          local
              ? 'No account exists: erase everything Gym Buddy keeps on this phone'
              : 'Your account and all its data on your server, then this phone',
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DeleteAccountScreen())),
      ),
    );
  }
}
