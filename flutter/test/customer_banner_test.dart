import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/desktop/widgets/customer_banner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets('opens new banners from a hidden tab and fills the content area',
      (tester) async {
    var reads = 0;
    final client = MockClient((request) async {
      expect(request.url.path, '/api/v1/customer-banner');
      expect(request.headers.containsKey('authorization'), isFalse);
      final banner = ++reads <= 2 || reads == 4
          ? {
              'id': reads == 4 ? 'second-banner' : 'first-banner',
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
    var activations = 0;
    var visible = false;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: 500,
                height: 240,
                child: StatefulBuilder(
                  builder: (context, setState) => Visibility(
                    visible: visible,
                    maintainState: true,
                    child: CustomerBannerPanel(
                      client: client,
                      onActivated: () {
                        activations++;
                        setState(() => visible = true);
                      },
                    ),
                  ),
                )))));
    await tester.pumpAndSettle();
    expect(find.text('Εκπαιδευτικά webinars'), findsOneWidget);
    expect(find.text('Δηλώστε συμμετοχή'), findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);
    expect(find.text('OK'), findsNothing);
    expect(tester.getSize(find.byType(SingleChildScrollView)),
        const Size(476, 216));
    expect(activations, 1);

    await tester.pump(const Duration(seconds: 15));
    await tester.pumpAndSettle();
    expect(activations, 1);

    await tester.pump(const Duration(seconds: 15));
    await tester.pumpAndSettle();
    expect(find.text('Εκπαιδευτικά webinars'), findsNothing);
    expect(find.text('Δεν υπάρχει ενεργή ανακοίνωση.'), findsOneWidget);
    expect(activations, 1);

    await tester.pump(const Duration(seconds: 15));
    await tester.pumpAndSettle();
    expect(find.text('Εκπαιδευτικά webinars'), findsOneWidget);
    expect(activations, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(reads, 4);
  });
}
