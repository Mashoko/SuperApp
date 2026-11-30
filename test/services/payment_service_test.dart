import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mvvm_sip_demo/services/payment_service.dart';

void main() {
  test('pay sends no payment-provider credentials from the app', () async {
    late http.Request sent;
    final client = MockClient((request) async {
      sent = request;
      return http.Response(
        jsonEncode({'status': 'success', 'transaction_id': 'T1'}),
        200,
      );
    });

    final result = await AfricomPaymentService(client: client).pay(
      amount: 5,
      currency: 'USD',
      reference: 'SHOP-1',
      userId: 'u1',
      channel: 'ecocash',
    );

    expect(result.success, isTrue);
    final headerNames = sent.headers.keys.map((k) => k.toLowerCase());
    expect(headerNames, isNot(contains('x-integration-id')));
    expect(headerNames, isNot(contains('x-integration-key')));
    expect(sent.body, isNot(contains('integration')));
  });
}
