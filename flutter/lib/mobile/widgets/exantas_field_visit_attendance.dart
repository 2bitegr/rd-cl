import 'dart:async';

import 'package:flutter/material.dart';
import 'package:geolocator_platform_interface/geolocator_platform_interface.dart';

import '../../models/exantas_field_visit.dart';
import '../../models/exantas_field_visit_sync.dart';
import '../ui/ex_card.dart';
import '../ui/ex_status_pill.dart';
import '../ui/exantas_strings.dart';
import '../ui/exantas_theme.dart';

/// Everything the field-visit screens need from the outside world. Production
/// wires real GPS/camera/scanner; tests inject fakes (no plugins involved).
class FvEnv {
  const FvEnv({
    required this.sync,
    required this.locate,
    required this.pickPhoto,
    required this.scanBarcode,
    this.now = DateTime.now,
  });
  final ExantasFieldVisitSync sync;

  /// One GPS fix at arrival (15 s timeout); null = failed (arrival still recorded).
  final Future<FvFix?> Function() locate;
  final Future<({List<int> bytes, String mediaType})?> Function() pickPhoto;
  final Future<String?> Function(BuildContext context) scanBarcode;
  final DateTime Function() now;
}

enum FvLocationSettings implements Exception { app, location }

/// Location is requested only at arrival. Desktop stays free of GPS plugins.
Future<FvFix?> fvLocateOnce({GeolocatorPlatform? platform, DateTime Function()? now}) async {
  final geo = platform ?? GeolocatorPlatform.instance;
  try {
    if (!await geo.isLocationServiceEnabled()) throw FvLocationSettings.location;
    var permission = await geo.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await geo.requestPermission();
    }
    if (permission == LocationPermission.deniedForever) throw FvLocationSettings.app;
    if (permission != LocationPermission.always &&
        permission != LocationPermission.whileInUse) return null;

    Position? position;
    try {
      position = await geo.getCurrentPosition(
          locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.high,
              timeLimit: Duration(seconds: 15)));
    } on TimeoutException {
      position = await geo.getLastKnownPosition().timeout(const Duration(seconds: 2));
      if (position != null) {
        final age = (now ?? DateTime.now)().difference(position.timestamp);
        // A previous visit or future-dated sample is not an arrival fix.
        if (age.isNegative || age > const Duration(minutes: 2)) position = null;
      }
    }
    if (position == null) return null;
    return FvFix(position.latitude, position.longitude, position.accuracy, position.timestamp, isMocked: position.isMocked);
  } on FvLocationSettings {
    rethrow;
  } catch (_) {
    return null;
  }
}

String fvHm(DateTime t) {
  final l = t.toLocal();
  return '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
}

String fvErrorText(Object e) {
  final raw = e.toString().replaceFirst(RegExp(r'^(Exception|Bad state):\s*'), '');
  return FvStrings.errorFor(raw);
}

/// Arrival / pause / departure controls of the signed-in technician.
class FvAttendancePanel extends StatefulWidget {
  const FvAttendancePanel({super.key, required this.env, required this.visitId, this.showArrival = true});
  final FvEnv env;
  final String visitId;
  final bool showArrival;

  @override
  State<FvAttendancePanel> createState() => _FvAttendancePanelState();
}

class _FvAttendancePanelState extends State<FvAttendancePanel> {
  bool busy = false;
  String? error;
  FvLocationSettings? locationSettings;

  Future<void> _arrive(FieldVisit visit) async {
    final env = widget.env;
    final pressedAt = env.now();
    FvFix? fix;
    try {
      fix = await env.locate();
    } on FvLocationSettings catch (settings) {
      if (mounted) setState(() => locationSettings = settings);
    }
    if (!identical(env.sync.visit(visit.id), visit)) {
      throw StateError('Η επίσκεψη ή η σύνδεση Office άλλαξε.');
    }
    await env.sync.arrive(visit.id, fix: fix, at: pressedAt);
  }

  Future<void> _run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
      unawaited(widget.env.sync.sync().catchError((_) {}));
    } catch (e) {
      if (mounted) setState(() => error = fvErrorText(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sync = widget.env.sync;
    return ListenableBuilder(
        listenable: sync,
        builder: (context, _) {
          final v = sync.visit(widget.visitId);
          if (v == null) return const SizedBox.shrink();
          final a = v.myAttendance;
          final t = context.ex;
          final text = Theme.of(context).textTheme;
          final now = widget.env.now();
          final awaitingDeparture = v.localStatus == FvLocalStatus.awaiting;
          final locked = v.localStatus != FvLocalStatus.draft && v.localStatus != FvLocalStatus.awaiting;
          return ExCard(
              key: const ValueKey('fv-attendance'),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(FvStrings.attendance, style: text.labelLarge?.copyWith(color: t.textSecondary)),
                const SizedBox(height: ExantasTokens.space2),
                if (!a.arrived)
                  Text(FvStrings.notArrivedHint, style: text.bodySmall?.copyWith(color: t.textSecondary))
                else
                  Wrap(spacing: ExantasTokens.space2, runSpacing: ExantasTokens.space2, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    ExStatusPill(
                        a.departed
                            ? FvStrings.leftAt(fvHm(a.departureAt!))
                            : a.onPause
                                ? FvStrings.onPause
                                : FvStrings.arrivedAt(fvHm(a.arrivalAt!)),
                        status: a.departed ? ExStatus.neutral : (a.onPause ? ExStatus.warning : ExStatus.success)),
                    if (a.gpsMissing) const ExStatusPill(FvStrings.noGps, status: ExStatus.warning, icon: Icons.location_off_outlined),
                    Text(FvStrings.workedMinutes(fvFormatMinutes(a.workedMinutes(now))), style: text.bodyMedium),
                  ]),
                for (final warning in v.warnings.where(const {
                  'technician_overlap', 'clock_skew_suspected', 'gps_fix_outside_arrival',
                }.contains))
                  Text(FvStrings.errorFor(warning),
                      style: text.bodySmall?.copyWith(color: t.warning)),
                if (error != null) ...[
                  const SizedBox(height: ExantasTokens.space2),
                  Text(error!, key: const ValueKey('fv-attendance-error'), style: text.bodySmall?.copyWith(color: t.danger)),
                ],
                const SizedBox(height: ExantasTokens.space3),
                Wrap(spacing: ExantasTokens.space2, runSpacing: ExantasTokens.space2, children: [
                  if (!a.arrived && widget.showArrival && !locked && !awaitingDeparture)
                    FilledButton.icon(
                        key: const ValueKey('fv-arrive'),
                        onPressed: busy ? null : () => _run(() => _arrive(v)),
                        icon: const Icon(Icons.place_outlined),
                        label: const Text(FvStrings.arrive)),
                  if (locationSettings != null)
                    OutlinedButton.icon(
                      onPressed: busy ? null : () async {
                        final geo = GeolocatorPlatform.instance;
                        if (locationSettings == FvLocationSettings.app) {
                          await geo.openAppSettings();
                        } else {
                          await geo.openLocationSettings();
                        }
                      },
                      icon: const Icon(Icons.settings_outlined),
                      label: Text(locationSettings == FvLocationSettings.app
                          ? 'Ρυθμίσεις άδειας τοποθεσίας'
                          : 'Ενεργοποίηση τοποθεσίας'),
                    ),
                  if (a.isOpen && !locked) ...[
                    if (!awaitingDeparture) OutlinedButton.icon(
                        key: const ValueKey('fv-pause'),
                        onPressed: busy ? null : () => _run(() => a.onPause ? sync.endPause(v.id) : sync.startPause(v.id)),
                        icon: Icon(a.onPause ? Icons.play_arrow_rounded : Icons.pause_rounded),
                        label: Text(a.onPause ? FvStrings.resume : FvStrings.pause)),
                    OutlinedButton.icon(
                        key: const ValueKey('fv-depart'),
                        onPressed: busy ? null : () => _run(() => sync.depart(v.id)),
                        icon: const Icon(Icons.logout_rounded),
                        label: const Text(FvStrings.depart)),
                  ],
                ]),
              ]));
        });
  }
}

/// Ticking elapsed clock (display only; refreshes each 30 s).
class FvTimerPill extends StatefulWidget {
  const FvTimerPill({super.key, required this.attendance, required this.now});
  final FvAttendance attendance;
  final DateTime Function() now;
  @override
  State<FvTimerPill> createState() => _FvTimerPillState();
}

class _FvTimerPillState extends State<FvTimerPill> {
  Timer? _timer;
  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.attendance;
    if (!a.arrived) return const SizedBox.shrink();
    return Semantics(
        label: FvStrings.elapsedLabel,
        child: ExStatusPill(fvFormatClock(a.workedMinutes(widget.now())),
            status: a.onPause ? ExStatus.warning : ExStatus.success, icon: Icons.timer_outlined));
  }
}
