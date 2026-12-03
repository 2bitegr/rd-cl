import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/exantas_install_readiness.dart';

class ExantasUpdateSettings extends StatefulWidget {
  const ExantasUpdateSettings({
    super.key,
    required this.installed,
    this.client,
  });

  final bool installed;
  final InstallReadinessClient? client;

  @override
  State<ExantasUpdateSettings> createState() => _ExantasUpdateSettingsState();
}

class _ExantasUpdateSettingsState extends State<ExantasUpdateSettings> {
  late final _client = widget.client ?? InstallReadinessClient();
  InstallReadinessReport? _report;
  Timer? _expiry;
  Timer? _refresh;
  bool _checking = false;
  bool _requesting = false;
  bool _fresh = false;
  String? _message;

  @override
  void dispose() {
    _expiry?.cancel();
    _refresh?.cancel();
    super.dispose();
  }

  Future<void> _check() async {
    _refresh?.cancel();
    _expiry?.cancel();
    setState(() {
      _checking = true;
      _fresh = false;
    });
    try {
      final report = await _client.checkInstalled();
      if (!mounted) return;
      setState(() {
        _report = report;
        _fresh = true;
        _message = null;
      });
      _expiry = Timer(const Duration(seconds: 90), () {
        setState(() => _fresh = false);
      });
    } catch (_) {
      if (mounted) {
        setState(
            () => _message = 'Ο έλεγχος δεν ολοκληρώθηκε. Δοκιμάστε ξανά.');
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _install() async {
    setState(() {
      _requesting = true;
      _fresh = false;
      _message = null;
    });
    try {
      await _client.requestUpdate();
      if (!mounted) return;
      setState(() => _message =
          'Η υπηρεσία έλαβε το αίτημα και θα ελέγξει ξανά αν μπορεί να ξεκινήσει η εγκατάσταση.');
      _refresh = Timer(const Duration(seconds: 12), _check);
    } catch (_) {
      if (mounted) {
        setState(() => _message =
            'Η υπηρεσία δεν επιβεβαίωσε το αίτημα. Κάντε νέο έλεγχο.');
      }
    } finally {
      if (mounted) setState(() => _requesting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    final busy = _checking || _requesting;
    final canInstall = _fresh &&
        !busy &&
        report?.hasNewerTarget == true &&
        report?.ready == true;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('Ενημερώσεις rd-cl',
            style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        if (!widget.installed)
          const Text('Ο έλεγχος του Office απαιτεί εγκατεστημένο rd-cl.')
        else ...[
          if (report != null) ...[
            Text(
                'Εγκατεστημένη έκδοση · ${report.installedVersion ?? 'Μη επιβεβαιωμένη'}'),
            Text(
                'Έκδοση στο Office · ${report.targetVersion ?? 'Μη επιβεβαιωμένη'}'),
            Text(
                'Τελευταίος έλεγχος · ${_formatTime(context, report.checkedAt)}'),
            const SizedBox(height: 8),
            if (report.targetVersion != null &&
                report.installedVersion != null &&
                !report.hasNewerTarget &&
                !report.officeReasons.contains('release_revoked'))
              const Text('Δεν υπάρχει νεότερη έκδοση για εγκατάσταση.')
            else ...[
              for (final check in report.checks.where((c) => c.status != 'ok'))
                Text(check.code == 'runtime_idle'
                    ? 'Περιμένετε να ολοκληρωθούν οι ενεργές συνδέσεις.'
                    : installReadinessLabels[check.code] ??
                        'Απαιτείται έλεγχος από τεχνικό.'),
              for (final reason in report.officeReasons)
                Text(installReadinessLabels[reason] ??
                    'Το Office δεν επιβεβαίωσε την ετοιμότητα.'),
            ],
          ],
          if (_message != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_message!, semanticsLabel: _message),
            ),
          if (busy) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(
              semanticsLabel: _checking
                  ? 'Έλεγχος ενημερώσεων'
                  : 'Αποστολή αιτήματος ενημέρωσης',
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                onPressed: busy ? null : _check,
                child: const Text('Έλεγχος για ενημερώσεις'),
              ),
              if (report?.hasNewerTarget == true)
                FilledButton(
                  onPressed: canInstall ? _install : null,
                  child: const Text('Εγκατάσταση ενημέρωσης'),
                ),
            ],
          ),
        ],
      ],
    );
  }

  String _formatTime(BuildContext context, DateTime value) {
    final local = value.toLocal();
    final formats = MaterialLocalizations.of(context);
    return '${formats.formatCompactDate(local)} '
        '${formats.formatTimeOfDay(TimeOfDay.fromDateTime(local))}';
  }
}
