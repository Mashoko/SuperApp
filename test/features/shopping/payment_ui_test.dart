import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/viewmodels/shop_payment_viewmodel.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/views/payment_status_view.dart';
import 'package:mvvm_sip_demo/services/payment_service.dart';
import 'package:mvvm_sip_demo/shared/widgets/payment_method_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('normalizeZimMobile (app side matches the backend rule)', () {
    test('accepts local and international forms', () {
      expect(normalizeZimMobile('077 000 0000'), '0770000000');
      expect(normalizeZimMobile('+263770000000'), '0770000000');
      expect(normalizeZimMobile('263-77-000-0000'), '0770000000');
    });
    test('rejects junk and wrong lengths', () {
      expect(normalizeZimMobile('abc'), isNull);
      expect(normalizeZimMobile('077000000'), isNull);
      expect(normalizeZimMobile('0670000000'), isNull);
    });
  });

  group('PaymentMethodSheet', () {
    Future<PaymentChoice?> open(WidgetTester tester, {String? initialPhone}) async {
      PaymentChoice? result;
      var closed = false;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await PaymentMethodSheet.show(context,
                    amount: 7.25, initialPhone: initialPhone);
                closed = true;
              },
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      addTearDown(() => expect(closed, isTrue));
      return result;
    }

    testWidgets('pre-fills the phone from the SIP username and returns it normalised', (tester) async {
      await open(tester, initialPhone: '+263770000000');
      expect(find.text('Pay \$7.25'), findsOneWidget);
      expect(find.widgetWithText(TextField, '0770000000'), findsOneWidget);
      await tester.tap(find.byKey(const Key('payment-submit')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('payment-submit')), findsNothing);
    });

    testWidgets('an invalid number shows an error and keeps the sheet open', (tester) async {
      await open(tester);
      await tester.enterText(find.byKey(const Key('payment-phone')), '12');
      await tester.tap(find.byKey(const Key('payment-submit')));
      await tester.pump();
      expect(find.text('Enter a valid Zimbabwean mobile number, for example 077 123 4567.'), findsOneWidget);
      expect(find.byKey(const Key('payment-submit')), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
    });

    testWidgets('card needs no phone number', (tester) async {
      await open(tester);
      await tester.tap(find.byKey(const Key('method-card')));
      await tester.pump();
      expect(find.byKey(const Key('payment-phone')), findsNothing);
      await tester.tap(find.byKey(const Key('payment-submit')));
      await tester.pumpAndSettle();
    });

    testWidgets('phone input text is at least 16px (no iOS zoom)', (tester) async {
      await open(tester);
      final field = tester.widget<TextField>(find.byKey(const Key('payment-phone')));
      expect(field.style!.fontSize, greaterThanOrEqualTo(16));
      expect(field.keyboardType, TextInputType.phone);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
    });
  });

  group('PaymentStatusView', () {
    Map<String, dynamic> p(String status, {String method = 'ecocash', String? redirect}) => {
          'reference': 'SA-0123456789abcdef',
          'status': status,
          'method': method,
          'amount': 7.25,
          'currency': 'USD',
          'message': 'server message $status',
          'instructions': method == 'card' ? null : 'Dial *151#',
          'redirectUrl': redirect,
        };

    Future<ShopPaymentViewModel> model(List<Map<String, dynamic>> answers) async {
      SharedPreferences.setMockInitialValues({});
      var i = 0;
      final client = MockClient((req) async {
        final body = answers[i < answers.length ? i : answers.length - 1];
        i += 1;
        return http.Response(jsonEncode({'payment': body}), req.method == 'POST' ? 201 : 200);
      });
      final vm = ShopPaymentViewModel(ShopPaymentService(client: client), PendingPaymentStore(),
          pollInterval: const Duration(hours: 1));
      return vm;
    }

    Future<void> show(WidgetTester tester, ShopPaymentViewModel vm,
        {Future<bool> Function(Uri)? openPage}) async {
      await tester.pumpWidget(MaterialApp(
        home: ChangeNotifierProvider.value(
          value: vm,
          child: PaymentStatusView(openPage: openPage ?? (_) async => true),
        ),
      ));
      await tester.pump();
    }

    testWidgets('mobile money: shows "Waiting for your approval", the instructions and the amount', (tester) async {
      final vm = await model([p('sent')]);
      await tester.runAsync(() => vm.start(method: ShopPaymentMethod.ecocash, phone: '0770000000'));
      await show(tester, vm);
      expect(find.text('Waiting for your approval'), findsOneWidget);
      expect(find.text('Dial *151#'), findsOneWidget);
      expect(find.text('USD 7.25'), findsOneWidget);
      expect(find.text('SA-0123456789abcdef'), findsOneWidget);
      expect(find.byKey(const Key('check-again')), findsOneWidget);
      vm.stopWatching();
    });

    testWidgets('card: opens the Paynow page once by itself', (tester) async {
      final vm = await model([p('sent', method: 'card', redirect: 'https://www.paynow.co.zw/Payment/X')]);
      await tester.runAsync(() => vm.start(method: ShopPaymentMethod.card));
      final opened = <Uri>[];
      await show(tester, vm, openPage: (u) async {
        opened.add(u);
        return true;
      });
      await tester.pump();
      expect(opened, [Uri.parse('https://www.paynow.co.zw/Payment/X')]);
      expect(find.text('Waiting for Paynow'), findsOneWidget);
      expect(find.byKey(const Key('open-paynow')), findsOneWidget);
      vm.stopWatching();
    });

    testWidgets('"Check again" updates to paid from the backend', (tester) async {
      final vm = await model([p('sent'), p('paid')]);
      await tester.runAsync(() => vm.start(method: ShopPaymentMethod.ecocash, phone: '0770000000'));
      await show(tester, vm);
      await tester.runAsync(() => vm.checkNow());
      await tester.pump();
      expect(find.text('Order confirmed'), findsOneWidget);
      expect(find.byKey(const Key('payment-done')), findsOneWidget);
    });

    testWidgets('cancelled shows the reason and a retry button', (tester) async {
      final vm = await model([p('sent'), p('cancelled')]);
      await tester.runAsync(() => vm.start(method: ShopPaymentMethod.ecocash, phone: '0770000000'));
      await tester.runAsync(() => vm.checkNow());
      await show(tester, vm);
      expect(find.text('Payment cancelled'), findsOneWidget);
      expect(find.text('server message cancelled'), findsOneWidget);
      expect(find.byKey(const Key('payment-retry')), findsOneWidget);
    });
  });
}
