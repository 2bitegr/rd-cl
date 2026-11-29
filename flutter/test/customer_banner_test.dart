import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/desktop/widgets/customer_banner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets('shows the Office announcement, then removes it after withdrawal',
      (tester) async {
    var reads = 0;
    final client = MockClient((request) async {
      expect(request.url.path, '/api/v1/customer-banner');
      expect(request.headers.containsKey('authorization'), isFalse);
      final banner = ++reads == 1
          ? {
              'title': 'Εκπαιδευτικά webinars',
              'body': 'Ενημέρωση για όλους τους πελάτες.',
              'label': 'Δηλώστε συμμετοχή',
              'url': 'https://exantas.eu/webinars',
              'image': null,
            }
          : null;
      return http.Response.bytes(
          utf8.encode(jsonEncode({'banner': banner})), 200);
    });
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: CustomerBannerPanel(client: client))));
    await tester.pumpAndSettle();
    expect(find.text('Εκπαιδευτικά webinars'), findsOneWidget);
    expect(find.text('Δηλώστε συμμετοχή'), findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);
    expect(find.text('OK'), findsNothing);

    await tester.pump(const Duration(seconds: 15));
    await tester.pumpAndSettle();
    expect(find.text('Εκπαιδευτικά webinars'), findsNothing);
    expect(find.text('Δεν υπάρχει ενεργή ανακοίνωση.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(reads, 2);
  });
}
