import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/viewmodels/shop_payment_viewmodel.dart';
import 'package:mvvm_sip_demo/services/payment_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const ref = 'SA-0123456789abcdef';

Map<String, dynamic> payment(String status, {String method = 'ecocash'}) => {
      'reference': ref,
      'status': status,
      'method': method,
      'amount': 7.25,
      'currency': 'USD',
      'message': 'msg $status',
    };

/// Fake backend: checkout answers [startStatus]; each status check pops the
/// next entry of [polls] (repeating the last one). null means "offline".
class FakeBackend {
  FakeBackend({this.startStatus = 201, List<Object?>? polls})
      : polls = polls ?? ['sent'];

  int startStatus;
  final List<Object?> polls;
  int pollCount = 0;

  http.Client get client => MockClient((req) async {
        if (req.method == 'POST') {
          if (startStatus == 400) {
            return http.Response(jsonEncode({'message': 'Your cart is empty.'}), 400);
          }
          return http.Response(jsonEncode({'payment': payment('sent')}), startStatus);
        }
        final next = polls[pollCount < polls.length ? pollCount : polls.length - 1];
        pollCount += 1;
        if (next == null) throw http.ClientException('offline');
        if (next == 404) return http.Response('{}', 404);
        return http.Response(jsonEncode({'payment': payment(next as String)}), 200);
      });
}

void main() {
  late PendingPaymentStore store;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store = PendingPaymentStore();
  });

  ShopPaymentViewModel vm(FakeBackend b) => ShopPaymentViewModel(
        ShopPaymentService(client: b.client),
        store,
        pollInterval: const Duration(milliseconds: 10),
      );

  test('start saves the reference and polls until paid, then forgets it', () async {
    final b = FakeBackend(polls: ['sent', 'sent', 'paid']);
    final model = vm(b);
    expect(await model.start(method: ShopPaymentMethod.ecocash, phone: '0770000000'), isTrue);
    expect(model.payment!.status, 'sent');
    expect(await store.load(), ref);

    await Future<void>.delayed(const Duration(milliseconds: 120));

    expect(model.payment!.isPaid, isTrue);
    expect(await store.load(), isNull);
    final countAfterPaid = b.pollCount;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(b.pollCount, countAfterPaid, reason: 'polling stops once paid');
    model.dispose();
  });

  test('cancelled ends the payment and clears the saved reference', () async {
    final model = vm(FakeBackend(polls: ['cancelled']));
    await model.start(method: ShopPaymentMethod.onemoney, phone: '0710000000');
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(model.payment!.status, 'cancelled');
    expect(await store.load(), isNull);
    model.dispose();
  });

  test('offline while checking keeps the payment pending and saved', () async {
    final model = vm(FakeBackend(polls: [null]));
    await model.start(method: ShopPaymentMethod.ecocash, phone: '0770000000');
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(model.isOffline, isTrue);
    expect(model.payment!.status, 'sent');
    expect(await store.load(), ref);
    model.dispose();
  });

  test('a start error is shown and nothing is saved', () async {
    final model = vm(FakeBackend(startStatus: 400));
    expect(await model.start(method: ShopPaymentMethod.ecocash, phone: '0770000000'), isFalse);
    expect(model.error, 'Your cart is empty.');
    expect(await store.load(), isNull);
    model.dispose();
  });

  test('409 follows the payment already in progress', () async {
    final model = vm(FakeBackend(startStatus: 409));
    expect(await model.start(method: ShopPaymentMethod.ecocash, phone: '0770000000'), isTrue);
    expect(model.payment!.reference, ref);
    model.dispose();
  });

  test('after a restart, resumeSaved picks the open payment back up', () async {
    await store.save(ref);
    final model = vm(FakeBackend(polls: ['sent']));
    expect(await model.resumeSaved(), isTrue);
    expect(model.payment!.reference, ref);
    model.dispose();
  });

  test('resumeSaved forgets a reference the backend does not know', () async {
    await store.save(ref);
    final model = vm(FakeBackend(polls: [404]));
    expect(await model.resumeSaved(), isFalse);
    expect(await store.load(), isNull);
    model.dispose();
  });

  test('resumeSaved keeps the reference when offline', () async {
    await store.save(ref);
    final model = vm(FakeBackend(polls: [null]));
    expect(await model.resumeSaved(), isFalse);
    expect(model.isOffline, isTrue);
    expect(await store.load(), ref);
    model.dispose();
  });

  test('a payment that finished while the app was closed is shown and cleared', () async {
    await store.save(ref);
    final model = vm(FakeBackend(polls: ['paid']));
    expect(await model.resumeSaved(), isFalse);
    expect(model.payment!.isPaid, isTrue);
    expect(await store.load(), isNull);
    model.dispose();
  });

  test('stopWatching stops polling but keeps the payment saved', () async {
    final b = FakeBackend(polls: ['sent']);
    final model = vm(b);
    await model.start(method: ShopPaymentMethod.ecocash, phone: '0770000000');
    model.stopWatching();
    final n = b.pollCount;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(b.pollCount, n);
    expect(await store.load(), ref);
    model.dispose();
  });
}
