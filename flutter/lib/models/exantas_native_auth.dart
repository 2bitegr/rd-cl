import 'dart:async';
import 'dart:convert';
import 'dart:math';

/// Keep RustDesk numeric and custom IDs intact while retaining the configured
/// self-hosted server. Direct-IP and URI/server overrides bypass provider audit.
String normalizeAndroidPeerId(String input) {
  final id = input.replaceAll(' ', '').trim();
  if (id.isEmpty || id.length > 128 || RegExp(r'[\s.@:/\\?#\x00-\x1f\x7f]').hasMatch(id)) {
    throw const FormatException('Εισάγετε RustDesk ID του υπάρχοντος server.');
  }
  return id;
}


/// The pinned native API acknowledges authenticated logout with HTTP 200/null.
/// A JSON 401 `{"error": ...}` from that API means the token is already
/// invalid there, so the local token can go too. An HTML proxy reply or any
/// other rejection must not erase the migration token.
bool legacyLogoutConfirmed(int statusCode, String body) {
  if (statusCode != 200 && statusCode != 401) return false;
  try {
    final decoded = jsonDecode(body);
    if (statusCode == 200) return decoded == null;
    return decoded is Map && decoded['error'] is String &&
        (decoded['error'] as String).isNotEmpty;
  } on FormatException {
    return false;
  }
}

/// Pure native-lease policy. Network/storage adapters live in the companion.
class ExantasNativeIdentity {
  const ExantasNativeIdentity(
      this.apiBase, this.actor, this.companion, this.peer);
  final String apiBase, actor, companion, peer;
  bool sameAs(ExantasNativeIdentity other) =>
      apiBase == other.apiBase &&
      actor == other.actor &&
      companion == other.companion &&
      peer == other.peer;
}

String nativeApiOrigin(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      (uri.path.isNotEmpty && uri.path != '/')) {
    throw const FormatException('Απαιτείται ασφαλής διεύθυνση RustDesk API.');
  }
  return uri.origin;
}

Map<String, dynamic> validateNativeLease(Map<String, dynamic> value,
    ExantasNativeIdentity identity, String nativeApi, int now, {int contractVersion = 1}) {
  final token = value['access_token'];
  final expiry = value['expires_at'];
  if (value['status'] != 'ok' ||
      value['contract_version'] != contractVersion ||
      value['office_user_id'] != identity.actor ||
      value['peer_id'] != identity.peer ||
      value['pairing_id'] is! String ||
      (value['pairing_id'] as String).isEmpty ||
      token is! String ||
      token.isEmpty ||
      token.length > 8192 ||
      expiry is! int ||
      expiry <= now + 15 ||
      expiry > now + 330 ||
      nativeApiOrigin(value['native_api_base'] is String
              ? value['native_api_base']
              : '') !=
          nativeApiOrigin(nativeApi)) {
    throw const FormatException(
        'Δεν επιβεβαιώθηκε η ταυτότητα σύνδεσης RustDesk.');
  }
  return {
    'office_api_base': identity.apiBase,
    for (final key in [
      'access_token',
      'expires_at',
      'office_user_id',
      'pairing_id',
      'peer_id',
      'native_api_base'
    ])
      key: value[key]
  };
}

/// Serializes login, refresh and logout across companion service instances.
/// Late exchange responses must recheck identity before any credential write.
class ExantasNativeAuthFence {
  Future<void>? _current;
  Future<T> run<T>(Future<T> Function() action) async {
    if (_current != null) {
      throw StateError('Μια αλλαγή σύνδεσης Office είναι ήδη σε εξέλιξη.');
    }
    return await _start(action);
  }

  /// Readiness checks wait for an in-flight change and then check again
  /// instead of failing: a Caller Popup link can arrive while the periodic
  /// native refresh is running. Login/logout keep failing fast via [run].
  Future<T> runWhenIdle<T>(Future<T> Function() action) async {
    while (_current != null) {
      try {
        await _current;
      } catch (_) {}
    }
    return await _start(action);
  }

  // Claimed synchronously after the idle check, so callers never overlap.
  Future<T> _start<T>(Future<T> Function() action) async {
    final done = Completer<void>();
    _current = done.future;
    try {
      return await action();
    } finally {
      _current = null;
      done.complete();
    }
  }

  Future<Map<String, dynamic>> exchange({
    required ExantasNativeIdentity before,
    required Future<ExantasNativeIdentity> Function() current,
    required Future<Map<String, dynamic>> Function() request,
    required Future<void> Function(Map<String, dynamic>) store,
    required String nativeApi,
    required int Function() now,
    int contractVersion = 1,
  }) async {
    final response = await request();
    final lease = validateNativeLease(response, before, nativeApi, now(), contractVersion: contractVersion);
    if (!before.sameAs(await current())) {
      throw StateError('Η σύνδεση Office άλλαξε. Συνδεθείτε ξανά.');
    }
    await store(lease);
    return lease;
  }
}

/// Office's persistent pairing renews short support-only grants; expiration
/// means refresh, never implicit logout or retention of the user's password.
// The current Office JWT already carries its issuing clock. Read those claims
// only for local scheduling. Office still verifies the signature and authority.
int? _officeStaffIssuedAt(Map<String, dynamic> value) {
  final token = value['access_token'] as String;
  final segments = token.split('.');
  if (segments.length != 3) return null;
  try {
    final claims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(segments[1]))));
    if (claims is! Map || claims['token_type'] != 'rustdesk_companion_staff' ||
        claims['iat'] is! int || claims['exp'] != value['expires_at'] ||
        claims['office_user_id'] != value['office_user_id'] ||
        claims['peer_id'] != value['peer_id'] ||
        claims['pairing_id'] != value['pairing_id']) return null;
    return claims['iat'] as int;
  } on FormatException {
    return null;
  }
}

Map<String, dynamic> validateOfficeStaffLease(Map<String, dynamic> value,
    ExantasNativeIdentity identity, int now) {
  const invalid = FormatException('Δεν επιβεβαιώθηκε η άδεια υποστήριξης Office.');
  if (value['status'] != 'ok' || value['contract_version'] != 1 ||
      value['office_user_id'] != identity.actor || value['peer_id'] != identity.peer ||
      value['pairing_id'] is! String || (value['pairing_id'] as String).isEmpty ||
      value['access_token'] is! String || (value['access_token'] as String).isEmpty ||
      (value['access_token'] as String).length > 8192 || value['expires_at'] is! int) {
    throw invalid;
  }
  final issuedAt = _officeStaffIssuedAt(value);
  final lifetime = (value['expires_at'] as int) - (issuedAt ?? now);
  if (lifetime <= (issuedAt == null ? 15 : 0) || lifetime > 330) throw invalid;
  return {for (final key in ['status', 'contract_version', 'office_user_id', 'pairing_id', 'peer_id', 'access_token', 'expires_at']) key: value[key],
    'office_api_base': identity.apiBase, 'companion_token': identity.companion,
    if (issuedAt != null) 'clock_offset_seconds': issuedAt - now};
}

String cachedOfficeStaffToken(Map<String, dynamic> lease, ExantasNativeIdentity identity, int now) {
  if (lease['office_api_base'] != identity.apiBase || lease['office_user_id'] != identity.actor ||
      lease['peer_id'] != identity.peer || lease['companion_token'] != identity.companion) return '';
  try {
    final checked = validateOfficeStaffLease(lease, identity, now);
    final offset = lease['clock_offset_seconds'];
    // Use the original offset, never recalculate it from an older cached JWT.
    // A large backward adjustment also invalidates the cached grant.
    final serverNow = now + (offset is int ? offset : 0);
    final remaining = (checked['expires_at'] as int) - serverNow;
    return remaining > 30 && remaining <= 330 ? checked['access_token'] as String : '';
  } on FormatException {
    return '';
  }
}
Future<Map<String, dynamic>> exchangeOfficeStaffLease({
  required ExantasNativeIdentity before,
  required Future<ExantasNativeIdentity> Function() current,
  required Future<Map<String, dynamic>> Function() request,
  required Future<void> Function(Map<String, dynamic>) store,
  required int Function() now,
}) async {
  final lease = validateOfficeStaffLease(await request(), before, now());
  if (!before.sameAs(await current())) throw StateError('Η σύνδεση Office άλλαξε.');
  await store(lease);
  return lease;
}

/// Validate only the current source response; never accept a provider secret or
/// another source as evidence that this installation was approved.
Map<String, dynamic> validateOfficeInstallation(Map<String, dynamic> response, String peer) {
  final rows = response['installations'];
  if (response['status'] != 'ok' || rows is! List || rows.length != 1 || rows.first is! Map) {
    throw const FormatException('Δεν επιβεβαιώθηκε η εγγραφή εγκατάστασης.');
  }
  final row = Map<String, dynamic>.from(rows.first as Map);
  if (row['peer_id'] != peer || row['id'] is! String ||
      !RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$').hasMatch(row['id']) ||
      row['key_fingerprint'] is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(row['key_fingerprint']) ||
      !['pending', 'approved', 'revoked'].contains(row['state'])) {
    throw const FormatException('Δεν επιβεβαιώθηκε η ταυτότητα εγκατάστασης.');
  }
  return row;
}

/// One random capability per protected installation profile, shared across
/// Office operator changes. A failed request never rotates or erases it.
Future<String> officeInstallationKey({
  required Future<String> Function() load,
  required Future<void> Function(String) save,
}) async {
  var key = await load();
  if (key.isEmpty) {
    final random = Random.secure();
    key = base64Encode(List<int>.generate(32, (_) => random.nextInt(256)));
    await save(key);
  }
  try {
    final bytes = base64Decode(key);
    if (bytes.length == 32 && base64Encode(bytes) == key) return key;
  } on FormatException { /* fail closed without replacing the approved key */ }
  throw const FormatException('Δεν επιβεβαιώθηκε το αποδεικτικό εγκατάστασης. Απαιτείται έλεγχος διαχειριστή.');
}
