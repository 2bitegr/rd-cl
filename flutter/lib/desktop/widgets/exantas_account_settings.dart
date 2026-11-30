import '../../models/exantas_office_work.dart' show describeOfficeError;
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class ExantasAccountStatus {
  const ExantasAccountStatus({
    required this.signedIn,
    required this.name,
    required this.role,
    required this.nativeReady,
    required this.legacySignedIn,
    this.nativeRecoveryRequired,
  });

  final bool signedIn;
  final String name;
  final String role;
  final bool nativeReady;
  final bool legacySignedIn;
  // Android distinguishes an ambiguous issuance from ordinary lease expiry.
  // Unspecified preserves the existing Windows account presentation.
  final bool? nativeRecoveryRequired;
  bool get needsNativeRetry => nativeRecoveryRequired ?? !nativeReady;
}

/// One Office sign-in surface. Native authentication remains service-owned.
class ExantasAccountSettings extends StatefulWidget {
  const ExantasAccountSettings({super.key,
    required this.loadStatus,
    required this.login,
    required this.logout,
    required this.confirmNative,
    required this.logoutLegacy,
    required this.nativeRequired,
    this.renewInstallation,
    this.logoutWarning,
  });

  final Future<ExantasAccountStatus> Function() loadStatus;
  final Future<void> Function(String, String) login;
  final Future<void> Function() logout;
  final Future<void> Function() confirmNative;
  final Future<void> Function() logoutLegacy;
  final bool nativeRequired;
  final Future<void> Function()? renewInstallation;
  /// Optional: text describing unsent local work. When it returns text, the
  /// technician confirms before signing out (the work stays on this device).
  final Future<String?> Function()? logoutWarning;

  @override
  State<ExantasAccountSettings> createState() => _ExantasAccountSettingsState();
}

class _ExantasAccountSettingsState extends State<ExantasAccountSettings> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  ExantasAccountStatus? _status;
  String? _error;
  bool _busy = false;
  bool _showPassword = false;
  Future<void>? _refreshPending;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!_busy) _refresh();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _refresh() {
    if (!mounted) return Future.value();
    return _refreshPending ??= _load().whenComplete(() => _refreshPending = null);
  }

  Future<void> _load() async {
    final recovering = _status == null;
    try {
      final status = await widget.loadStatus();
      if (mounted) setState(() {
        _status = status;
        if (recovering) _error = null;
      });
    } catch (_) {
      // Do not allow sign-in while the local identity state is unknown.
      if (mounted) setState(() {
        _status = null;
        _error = 'Δεν ήταν δυνατός ο έλεγχος του λογαριασμού. Δοκιμάστε ξανά.';
      });
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() { _busy = true; _error = null; });
    try {
      await _refreshPending;
      if (!mounted) return;
      if (_status == null) {
        throw StateError('Δεν επιβεβαιώθηκε η τοπική κατάσταση του λογαριασμού.');
      }
      await action();
    } catch (e) {
      if (mounted) setState(() {
        _error = describeOfficeError(e);
      });
    } finally {
      if (mounted) _password.clear();
      await _refresh();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _login() => _run(() async {
        if (_email.text.trim().isEmpty || _password.text.isEmpty) {
          throw StateError('Συμπληρώστε email και κωδικό Office.');
        }
        await widget.login(_email.text, _password.text);
        TextInput.finishAutofillContext();
      });

  Future<void> _confirmLogout() async {
    String? warning;
    try {
      warning = await widget.logoutWarning?.call();
    } catch (_) {
      warning = 'Δεν επιβεβαιώθηκε αν υπάρχουν εργασίες που δεν έχουν σταλεί.';
    }
    if (!mounted) return;
    if (warning != null) {
      final ok = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
        title: const Text('Αποσύνδεση από το Office;'),
        content: Text('$warning\n\nΘα μείνουν σε αυτή τη συσκευή και θα σταλούν '
            'όταν ξανασυνδεθείτε με τον ίδιο λογαριασμό.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Ακύρωση')),
          TextButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Αποσύνδεση')),
        ],
      ));
      if (ok != true || !mounted) return;
    }
    await _run(widget.logout);
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    final enabled = !_busy && status != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Exantas Office'),
        const SizedBox(height: 8),
        const Text('Συνδεθείτε με τον λογαριασμό Office. '
            'Η πρόσβαση απομακρυσμένης υποστήριξης ελέγχεται από τα δικαιώματά σας.'),
        if (widget.renewInstallation != null) const Text('Το ίδιο κοινό rd-cl χρησιμοποιείται σε όλους τους υπολογιστές τεχνικών. '
            'Κάθε εγκατάσταση εγκρίνεται μία φορά στο Office· κάθε τεχνικός συνδέεται με τον δικό του λογαριασμό.'),
        if ((status == null && _error == null) || _busy) ...[
          const SizedBox(height: 12),
          const LinearProgressIndicator(),
        ],
        if (status?.legacySignedIn == true) ...[
          const SizedBox(height: 12),
          const Text('Υπάρχει ξεχωριστή σύνδεση RustDesk σε αυτή τη συσκευή. '
              'Αποσυνδεθείτε πρώτα για να συνεχίσετε με το Office. '
              'Ο χρήστης και το ID δεν διαγράφονται.'),
          OutlinedButton(
            onPressed: enabled ? () => _run(widget.logoutLegacy) : null,
            child: const Text('Αποσύνδεση παλιού λογαριασμού RustDesk'),
          ),
        ] else if (status?.signedIn == true) ...[
          const SizedBox(height: 12),
          Text(status!.name),
          Text(status.role == 'technician' ? 'Τεχνικός υποστήριξης'
              : status.role == 'admin' ? 'Διαχειριστής' : 'Χρήστης Office'),
          if (widget.nativeRequired)
            Text(status.nativeReady ? 'RustDesk: έτοιμο για σύνδεση'
                : status.nativeRecoveryRequired == false
                    ? 'RustDesk: αυτόματη ανανέωση κατά τη σύνδεση'
                    : 'RustDesk: η σύνδεση δεν έχει επιβεβαιωθεί'),
          if (widget.nativeRequired && status.needsNativeRetry)
            OutlinedButton(
              onPressed: enabled ? () => _run(widget.confirmNative) : null,
              child: Text(status.nativeRecoveryRequired == true
                  ? 'Επανάληψη σύνδεσης RustDesk' : 'Επιβεβαίωση σύνδεσης'),
            ),
          if (widget.nativeRequired && !status.nativeReady && widget.renewInstallation != null)
            TextButton(
              onPressed: enabled ? () async {
                final confirmed = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
                  title: const Text('Νέα έγκριση εγκατάστασης'),
                  content: const Text('Χρησιμοποιήστε αυτή την ενέργεια μόνο αφού διαχειριστής Office ανακαλέσει την προηγούμενη έγκριση αυτής της εγκατάστασης. '
                      'Το νέο αίτημα θα χρειαστεί έγκριση. Το ID και το ιστορικό διατηρούνται.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Ακύρωση')),
                    TextButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Υποβολή νέου αιτήματος')),
                  ],
                ));
                if (confirmed == true && mounted) await _run(widget.renewInstallation!);
              } : null,
              child: const Text('Νέο αίτημα μετά από ανάκληση'),
            ),
          OutlinedButton(
            onPressed: enabled ? _confirmLogout : null,
            child: const Text('Αποσύνδεση από το Office'),
          ),
        ] else if (status != null) ...[
          AutofillGroup(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextField(
                key: const ValueKey('exantas-office-email'),
                controller: _email,
                enabled: enabled,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.next,
                autofillHints: const [AutofillHints.email, AutofillHints.username],
                autocorrect: false,
                decoration: const InputDecoration(labelText: 'Email Office'),
              ),
              TextField(
                key: const ValueKey('exantas-office-password'),
                controller: _password,
                enabled: enabled,
                obscureText: !_showPassword,
                enableSuggestions: false,
                autocorrect: false,
                textInputAction: TextInputAction.done,
                autofillHints: const [AutofillHints.password],
                onSubmitted: (_) { if (enabled) _login(); },
                decoration: InputDecoration(
                  labelText: 'Κωδικός Office',
                  suffixIcon: IconButton(
                    tooltip: _showPassword ? 'Απόκρυψη κωδικού' : 'Εμφάνιση κωδικού',
                    icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility),
                    onPressed: () => setState(() => _showPassword = !_showPassword),
                  ),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 12),
          ElevatedButton(
            key: const ValueKey('exantas-office-login'),
            onPressed: enabled ? _login : null,
            child: const Text('Σύνδεση'),
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!, semanticsLabel: 'Σφάλμα: $_error',
              style: TextStyle(color: Theme.of(context).colorScheme.error)),
          if (status == null)
            TextButton(onPressed: _busy ? null : _refresh,
                child: const Text('Επανάληψη ελέγχου')),
        ],
      ],
    );
  }
}
