import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:teknoycart/features/checkout/views/widgets/rotating_handoff_qr.dart';

/// FR-18 / NFR-07 / TC-18: the buyer's handover QR is a signed token that
/// rotates, never the static PIN.
void main() {
  const tokenA = 'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJhIn0.c2lnQQ';
  const tokenB = 'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJiIn0.c2lnQg';

  Widget host(HandoffQrFetcher fetcher, {Duration interval = const Duration(seconds: 30)}) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: RotatingHandoffQr(orderId: 'order-1', fetcher: fetcher, refreshInterval: interval),
        ),
      ),
    );
  }

  String? shownQrData(WidgetTester tester) {
    final finder = find.descendant(
      of: find.byKey(const Key('handoff_qr_image')),
      matching: find.byType(QrImageView),
    );
    if (finder.evaluate().isEmpty) return null;
    return (tester.widget<QrImageView>(finder).key as ValueKey<String>).value;
  }

  testWidgets('shows the signed token and swaps it on every refresh', (tester) async {
    final issued = [tokenA, tokenB];
    final requestedOrders = <String>[];
    await tester.pumpWidget(host((orderId) async {
      requestedOrders.add(orderId);
      return HandoffQrToken(token: issued[requestedOrders.length - 1], ttl: const Duration(seconds: 60));
    }));
    await tester.pump();

    expect(shownQrData(tester), tokenA);
    expect(find.byKey(const Key('handoff_qr_countdown')), findsOneWidget);

    await tester.pump(const Duration(seconds: 30));
    await tester.pump();

    expect(shownQrData(tester), tokenB);
    expect(requestedOrders, ['order-1', 'order-1']);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('refreshes before a short-lived token expires', (tester) async {
    var calls = 0;
    await tester.pumpWidget(host((_) async {
      calls++;
      return HandoffQrToken(token: calls.isOdd ? tokenA : tokenB, ttl: const Duration(seconds: 20));
    }));
    await tester.pump();
    expect(calls, 1);

    // TTL 20 s → refresh at 10 s, well before expiry, despite the 30 s default.
    await tester.pump(const Duration(seconds: 10));
    await tester.pump();
    expect(calls, 2);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('never falls back to a static QR when the server is unreachable', (tester) async {
    var calls = 0;
    await tester.pumpWidget(host((_) async {
      calls++;
      if (calls == 1) throw Exception('offline');
      return const HandoffQrToken(token: tokenA, ttl: Duration(seconds: 60));
    }));
    await tester.pump();

    expect(shownQrData(tester), isNull);
    expect(find.byKey(const Key('handoff_qr_unavailable')), findsOneWidget);
    expect(find.textContaining('type the PIN'), findsOneWidget);

    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump();
    expect(shownQrData(tester), tokenA);

    await tester.pumpWidget(const SizedBox());
  });

  test('isHandoffQrToken tells signed tokens apart from PINs', () {
    expect(isHandoffQrToken(tokenA), isTrue);
    expect(isHandoffQrToken('  $tokenA  '), isTrue);
    expect(isHandoffQrToken('123456'), isFalse);
    expect(isHandoffQrToken('not a token'), isFalse);
    expect(isHandoffQrToken('a.b'), isFalse);
  });
}
