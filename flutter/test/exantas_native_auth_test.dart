import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/models/exantas_native_auth.dart';

const identity = ExantasNativeIdentity(
    'https://office.invalid', 'actor', 'synthetic-companion', '1234567890');
Map<String, dynamic> valid() => {
      'status': 'ok',
      'contract_version': 1,
      'office_user_id': 'actor',
      'pairing_id': 'pair',
      'peer_id': '1234567890',
      'access_token': 'synthetic-native',
      'expires_at': 1240,
      'native_api_base': 'https://native.invalid'
    };
void main() {
  test('legacy migration accepts only the pinned native logout acknowledgement', () {
    expect(legacyLogoutConfirmed(200, 'null'), isTrue);
    expect(legacyLogoutConfirmed(200, ' null\n'), isTrue);
    for (final status in [204, 301, 401, 403, 500, 502]) {
      expect(legacyLogoutConfirmed(status, 'null'), isFalse);
    }
    // An already-invalid token: the native API answers JSON 401 with an error.
    expect(legacyLogoutConfirmed(401, '{"error":"Unauthorized"}'), isTrue);
    for (final body in ['', '<html>401</html>', '{}', '{"error":""}', '[]']) {
      expect(legacyLogoutConfirmed(401, body), isFalse);
    }
    expect(legacyLogoutConfirmed(403, '{"error":"Forbidden"}'), isFalse);
    for (final body in ['', '<html>proxy</html>', 'error code: 502', '{}',
      '{"error":"unauthorized"}', '[]', '"ok"']) {
      expect(legacyLogoutConfirmed(200, body), isFalse);
    }
  });
  test('lease is bound to Office source rather than provider-supplied metadata',
      () {
    expect(
        validateNativeLease(
            {...valid(), 'office_api_base': 'https://foreign.invalid'},
            identity,
            'https://native.invalid',
            1000)['office_api_base'],
        identity.apiBase);
  });
  test(
      'native credential requires exact owner, peer, provider and bounded lifetime',
      () {
    expect(
        validateNativeLease(
            valid(), identity, 'https://native.invalid/', 1000)['expires_at'],
        1240);
    for (final change in <Map<String, dynamic>>[
      {'office_user_id': 'other'},
      {'peer_id': 'other'},
      {'pairing_id': ''},
      {'expires_at': 1000},
      {'expires_at': 1331},
      {'expires_at': '1240'},
      {'contract_version': 2},
      {'access_token': ''},
      {'native_api_base': 'https://other.invalid'}
    ]) {
      expect(
          () => validateNativeLease({...valid(), ...change}, identity,
              'https://native.invalid', 1000),
          throwsFormatException);
    }
  });
  test(
      'native API origin cannot be downgraded, redirected or carry credentials',
      () {
    for (final url in [
      'http://native.invalid',
      'https://user:secret@native.invalid',
      'https://native.invalid/api',
      'https://native.invalid?secret=value'
    ]) {
      expect(() => nativeApiOrigin(url), throwsFormatException);
    }
  });
  test(
      'late response after actor, pairing, source or Office change never writes',
      () async {
    for (final other in [
      const ExantasNativeIdentity('https://office.invalid', 'other',
          'synthetic-companion', '1234567890'),
      const ExantasNativeIdentity(
          'https://office.invalid', 'actor', 'other-pairing', '1234567890'),
      const ExantasNativeIdentity('https://office.invalid', 'actor',
          'synthetic-companion', '9999999999'),
      const ExantasNativeIdentity(
          'https://other.invalid', 'actor', 'synthetic-companion', '1234567890')
    ]) {
      int writes = 0;
      await expectLater(
          ExantasNativeAuthFence().exchange(
              before: identity,
              current: () async => other,
              request: () async => valid(),
              store: (_) async {
                writes++;
              },
              nativeApi: 'https://native.invalid',
              now: () => 1000),
          throwsStateError);
      expect(writes, 0);
    }
  });
  test(
      'login, logout and refresh cannot overlap and failure releases the fence',
      () async {
    final fence = ExantasNativeAuthFence();
    final pending = Completer<void>();
    final held = fence.run(() async {
      await pending.future;
    });
    await expectLater(fence.run(() async {}), throwsStateError);
    pending.complete();
    await held;
    await expectLater(fence.run(() async {
      throw StateError('synthetic');
    }), throwsStateError);
    expect(await fence.run(() async => true), isTrue);
  });
  test('a readiness check waits for an in-flight refresh instead of failing',
      () async {
    final fence = ExantasNativeAuthFence();
    final events = <String>[];
    final pending = Completer<void>();
    final refresh = fence.run(() async {
      events.add('refresh-start');
      await pending.future;
      events.add('refresh-end');
    });
    final first = fence.runWhenIdle(() async {
      events.add('link-check');
      return 1;
    });
    final second = fence.runWhenIdle(() async {
      events.add('timer-check');
      return 2;
    });
    await Future<void>.delayed(Duration.zero);
    expect(events, ['refresh-start']);
    // Login/logout still fail fast while a change is in flight.
    await expectLater(fence.run(() async {}), throwsStateError);
    pending.complete();
    await refresh;
    expect(await first, 1);
    expect(await second, 2);
    expect(events, ['refresh-start', 'refresh-end', 'link-check', 'timer-check']);
    // A failed in-flight change still lets the waiting check run.
    final failing = fence.run(() async {
      await Future<void>.delayed(Duration.zero);
      throw StateError('synthetic');
    });
    final after = fence.runWhenIdle(() async => true);
    await expectLater(failing, throwsStateError);
    expect(await after, isTrue);
  });
  test('unconfirmed request is attempted once and writes nothing', () async {
    int calls = 0, writes = 0;
    await expectLater(
        ExantasNativeAuthFence().exchange(
            before: identity,
            current: () async => identity,
            request: () async {
              calls++;
              throw TimeoutException('synthetic');
            },
            store: (_) async {
              writes++;
            },
            nativeApi: 'https://native.invalid',
            now: () => 1000),
        throwsA(isA<TimeoutException>()));
    expect(calls, 1);
    expect(writes, 0);
  });
}
