import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mvvm_sip_demo/services/payment_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> paymentJson({String status = 'sent', String method = 'ecocash'}) => {
      'reference': 'SA-0123456789abcdef',
      'status': status,
      'method': method,
      'amount': 7.25,
      'currency': 'USD',
      'message': 'Check your phone and enter your PIN to approve the payment.',
      'instructions': 'Dial *151#',
      'expiresAt': '2026-11-30T10:00:00.000Z',
    };

void main() {
  group('startCheckout', () {
    test('sends method and phone only, never credentials or totals', () async {
      late http.Request sent;
      final service = ShopPaymentService(
        client: MockClient((req) async {
          sent = req;
          return http.Response(jsonEncode({'payment': paymentJson()}), 201);
        }),
      );

      final out = await service.startCheckout(
        method: ShopPaymentMethod.ecocash,
        phone: '0770000000',
        discountCode: 'TEN',
      );

      expect(out.ok, isTrue);
      expect(out.payment!.reference, 'SA-0123456789abcdef');
      expect(out.payment!.amount, 7.25);
      expect(sent.url.path, '/api/payments/shop/checkout');
      expect(jsonDecode(sent.body),
          {'method': 'ecocash', 'phone': '0770000000', 'discountCode': 'TEN'});
      final headers = sent.headers.keys.map((k) => k.toLowerCase());
      expect(headers, isNot(contains('x-integration-id')));
      expect(headers, isNot(contains('x-integration-key')));
    });

    test('card sends no phone', () async {
      late http.Request sent;
      final service = ShopPaymentService(
        client: MockClient((req) async {
          sent = req;
          return http.Response(
              jsonEncode({'payment': paymentJson(method: 'card')}), 201);
        }),
      );
      await service.startCheckout(method: ShopPaymentMethod.card, phone: '0770000000');
      expect(jsonDecode(sent.body), {'method': 'card'});
    });

    test('409 hands back the payment already in progress', () async {
      final service = ShopPaymentService(
        client: MockClient((_) async => http.Response(
            jsonEncode({'message': 'You already have a payment in progress.', 'payment': paymentJson()}),
            409)),
      );
      final out = await service.startCheckout(method: ShopPaymentMethod.ecocash, phone: '0770000000');
      expect(out.alreadyInProgress, isTrue);
      expect(out.payment!.reference, 'SA-0123456789abcdef');
    });

    test('400 shows the server message', () async {
      final service = ShopPaymentService(
        client: MockClient((_) async =>
            http.Response(jsonEncode({'message': 'Your cart is empty.'}), 400)),
      );
      final out = await service.startCheckout(method: ShopPaymentMethod.ecocash, phone: '0770000000');
      expect(out.ok, isFalse);
      expect(out.error, 'Your cart is empty.');
    });

    test('network failure gives the offline message', () async {
      final service = ShopPaymentService(
        client: MockClient((_) async => throw http.ClientException('down')),
      );
      final out = await service.startCheckout(method: ShopPaymentMethod.ecocash, phone: '0770000000');
      expect(out.error, ShopPaymentService.offlineMessage);
    });

    test('429 asks the customer to wait', () async {
      final service = ShopPaymentService(
        client: MockClient((_) async => http.Response('{}', 429)),
      );
      final out = await service.startCheckout(method: ShopPaymentMethod.ecocash, phone: '0770000000');
      expect(out.error, contains('Too many payment attempts'));
    });
  });

  group('fetch', () {
    test('returns the backend status', () async {
      final service = ShopPaymentService(
        client: MockClient((req) async {
          expect(req.url.path, '/api/payments/SA-0123456789abcdef');
          return http.Response(jsonEncode({'payment': paymentJson(status: 'paid')}), 200);
        }),
      );
      final out = await service.fetch('SA-0123456789abcdef');
      expect(out.payment!.isPaid, isTrue);
    });

    test('returns null when offline, so nothing is assumed', () async {
      final service = ShopPaymentService(
        client: MockClient((_) async => throw http.ClientException('down')),
      );
      final out = await service.fetch('SA-0123456789abcdef');
      expect(out.payment, isNull);
      expect(out.notFound, isFalse);
    });

    test('404 is reported as not found', () async {
      final service = ShopPaymentService(
        client: MockClient((_) async => http.Response('{}', 404)),
      );
      expect((await service.fetch('SA-0123456789abcdef')).notFound, isTrue);
    });
  });

  test('PendingPaymentStore saves, loads and clears', () async {
    SharedPreferences.setMockInitialValues({});
    final store = PendingPaymentStore();
    expect(await store.load(), isNull);
    await store.save('SA-1');
    expect(await store.load(), 'SA-1');
    await store.clear();
    expect(await store.load(), isNull);
  });
}
