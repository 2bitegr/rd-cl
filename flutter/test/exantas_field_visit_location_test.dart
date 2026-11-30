import 'dart:async';

import 'package:flutter_hbb/mobile/widgets/exantas_field_visit_attendance.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/models/exantas_field_visit.dart';
import 'package:geolocator_platform_interface/geolocator_platform_interface.dart';

class LocationFixture extends GeolocatorPlatform {
  bool enabled = true;
  LocationPermission permission = LocationPermission.whileInUse;
  Position? lastPosition;
  Position? currentPosition;
  LocationSettings? settings;
  int lastReads = 0;

  @override
  Future<bool> isLocationServiceEnabled() async => enabled;

  @override
  Future<LocationPermission> checkPermission() async => permission;

  @override
  Future<Position> getCurrentPosition({LocationSettings? locationSettings}) async {
    settings = locationSettings;
    return currentPosition ?? (throw TimeoutException('synthetic timeout'));
  }

  @override
  Future<Position?> getLastKnownPosition({bool forceLocationManager = false}) async {
    lastReads++;
    return lastPosition;
  }
}

void main() {
  final now = DateTime.utc(2026, 11, 27, 8);
  Position at(DateTime time, {bool isMocked = false}) => Position(
    latitude: 37.97, longitude: 23.72, timestamp: time, accuracy: 8,
    altitude: 0, altitudeAccuracy: 0, heading: 0, headingAccuracy: 0,
    speed: 0, speedAccuracy: 0, isMocked: isMocked,
  );

  test('high accuracy retains the coordinates, accuracy and capture time', () async {
    final platform = LocationFixture()..currentPosition = at(now, isMocked: true);
    final fix = (await fvLocateOnce(platform: platform, now: () => now))!;
    expect(fix.accuracyM, 8);
    expect(fix.isMocked, isTrue);
    expect(fix.at, now);
    expect(platform.settings?.accuracy, LocationAccuracy.high);
    expect(platform.lastReads, 0);
  });

  test('stored attendance preserves explicit mock evidence and reads legacy rows', () {
    final attendance = FvAttendance(arrivalAt: now, lat: 37, lng: 23, isMocked: false);
    expect(attendance.toBody()['arrival']['is_mocked'], false);
    expect(FvAttendance.fromJson(attendance.toJson()).isMocked, false);
    final legacy = FvAttendance.fromJson({'arrival': {'at': now.toIso8601String()}});
    expect(legacy.isMocked, isNull);
    expect(legacy.toBody()['arrival'].containsKey('is_mocked'), false);
  });

  test('timeout uses a recent cached fix but discards a stale one', () async {
    final platform = LocationFixture()..lastPosition = at(now.subtract(const Duration(seconds: 20)));
    expect(await fvLocateOnce(platform: platform, now: () => now), isNotNull);
    platform.lastPosition = at(now.subtract(const Duration(minutes: 3)));
    expect(await fvLocateOnce(platform: platform, now: () => now), isNull);
    expect(platform.lastReads, 2);
  });

  test('location disabled and permanently denied point to the relevant settings', () async {
    final platform = LocationFixture()..enabled = false;
    await expectLater(fvLocateOnce(platform: platform), throwsA(FvLocationSettings.location));
    platform
      ..enabled = true
      ..permission = LocationPermission.deniedForever;
    await expectLater(fvLocateOnce(platform: platform), throwsA(FvLocationSettings.app));
    expect(platform.settings, isNull);
  });
}
