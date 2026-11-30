import 'dart:async';

import 'package:flutter_hbb/models/exantas_office_work.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Dart exception prefixes never reach the technician', () {
    expect(describeOfficeError(StateError('Συμπληρώστε email.')),
        'Συμπληρώστε email.');
    expect(describeOfficeError(const FormatException('Λάθος μορφή.')),
        'Λάθος μορφή.');
    expect(cleanOfficeErrorText('Exception: Α\nBad state: Β'), 'Α\nΒ');
  });

  test('timeouts read as an Office connection problem', () {
    expect(describeOfficeError(TimeoutException('Το Office δεν απάντησε')),
        'Δεν υπάρχει σύνδεση με το Office. Δοκιμάστε ξανά.');
  });

  test('known English Office messages are shown in Greek', () {
    expect(describeOfficeError(Exception('Invalid email or password.')),
        'Λάθος email ή κωδικός Office.');
    expect(describeOfficeError(Exception('Invalid admin session.')),
        'Η σύνδεση με το Office έληξε. Συνδεθείτε ξανά.');
    expect(cleanOfficeErrorText('Exception: RustDesk ID is not ready yet.'),
        'Το RustDesk ID δεν είναι έτοιμο ακόμη. Δοκιμάστε ξανά σε λίγο.');
  });

  test('unknown text passes through unchanged', () {
    expect(cleanOfficeErrorText('Κάτι άλλο.'), 'Κάτι άλλο.');
  });
}
