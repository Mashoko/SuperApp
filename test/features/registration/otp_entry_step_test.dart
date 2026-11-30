import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvvm_sip_demo/core/services/otp_auth_service.dart';
import 'package:mvvm_sip_demo/features/registration/domain/usecases/register_user.dart';
import 'package:mvvm_sip_demo/features/registration/presentation/viewmodels/registration_viewmodel.dart';
import 'package:mvvm_sip_demo/features/registration/presentation/views/otp_entry_step.dart';
import 'package:provider/provider.dart';
import 'package:sip_ua/sip_ua.dart';

import 'registration_fakes.dart';

void main() {
  late FakeAuth auth;
  late RegistrationViewModel vm;
  late DateTime now;

  setUp(() async {
    auth = FakeAuth();
    now = DateTime(2026, 11, 30, 12);
    vm = RegistrationViewModel(RegisterUser(FakeRepo()), auth, FakeUsersClient(),
        SIPUAHelper(), clock: () => now);
    await vm.sendOtp('0771234567');
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ChangeNotifierProvider.value(
          value: vm,
          child: Consumer<RegistrationViewModel>(
            builder: (_, v, __) => Padding(
              padding: const EdgeInsets.all(20),
              child: OtpEntryStep(viewModel: v),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
  }

  TextField field(WidgetTester t) => t.widget<TextField>(find.byKey(const Key('otp-field')));

  testWidgets('focuses the field, offers one-time-code autofill and shows where it was sent',
      (tester) async {
    await pump(tester);
    final f = field(tester);
    expect(f.autofocus, isTrue);
    expect(f.autofillHints, contains(AutofillHints.oneTimeCode));
    expect(f.keyboardType, TextInputType.number);
    expect(find.textContaining('+263 77 ••• 4567', findRichText: true), findsOneWidget);
    expect(find.text('Enter the verification code sent to your WhatsApp.'), findsOneWidget);
  });

  testWidgets('typing one digit at a time verifies once, right after the sixth', (tester) async {
    auth.gate = Completer();
    await pump(tester);
    var typed = '';
    for (final d in '10777'.split('')) {
      typed += d;
      await tester.enterText(find.byKey(const Key('otp-field')), typed);
      await tester.pump();
    }
    expect(auth.verified, isEmpty);

    await tester.enterText(find.byKey(const Key('otp-field')), '107776');
    await tester.pump();
    expect(auth.verified, ['107776']);
    expect(find.text(RegistrationViewModel.msgVerifying), findsOneWidget);
    expect(field(tester).enabled, isFalse, reason: 'no further input while checking');
    expect(tester.testTextInput.isVisible, isFalse, reason: 'keyboard hidden');

    // Rebuilds while waiting send nothing more.
    await tester.pump(const Duration(seconds: 1));
    expect(auth.verified, ['107776']);
    auth.gate!.complete(const OtpVerifyResult.failed(OtpFailure.invalid));
    await tester.pumpAndSettle();
  });

  testWidgets('pasting a whole WhatsApp message verifies its code', (tester) async {
    await pump(tester);
    await tester.enterText(
        find.byKey(const Key('otp-field')), 'Your verification code is 107 776');
    await tester.pump();
    expect(find.text('107776'), findsOneWidget);
    expect(auth.verified, ['107776']);
    await tester.pumpAndSettle();
  });

  testWidgets('a wrong code shows the message, refocuses, and blocks resubmitting it',
      (tester) async {
    await pump(tester);
    await tester.enterText(find.byKey(const Key('otp-field')), '111111');
    await tester.pumpAndSettle();
    expect(find.text(RegistrationViewModel.msgInvalid), findsOneWidget);
    expect(field(tester).enabled, isTrue);
    expect(field(tester).focusNode!.hasFocus, isTrue);
    final button = tester.widget<ElevatedButton>(find.byKey(const Key('otp-verify-button')));
    expect(button.onPressed, isNull);

    await tester.enterText(find.byKey(const Key('otp-field')), '111112');
    await tester.pumpAndSettle();
    expect(auth.verified, ['111111', '111112']);
  });

  testWidgets('after a network error the button retries the same code', (tester) async {
    auth.next = const OtpVerifyResult.failed(OtpFailure.network);
    await pump(tester);
    await tester.enterText(find.byKey(const Key('otp-field')), '333333');
    await tester.pumpAndSettle();
    expect(find.text(RegistrationViewModel.msgNetwork), findsOneWidget);
    await tester.tap(find.byKey(const Key('otp-verify-button')));
    await tester.pumpAndSettle();
    expect(auth.verified, ['333333', '333333']);
  });

  testWidgets('resend shows a countdown and becomes available when it ends', (tester) async {
    await pump(tester);
    expect(find.text('Resend code in 60s'), findsOneWidget);
    expect(tester.widget<TextButton>(find.byKey(const Key('otp-resend'))).onPressed, isNull);

    now = now.add(const Duration(seconds: 60));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Resend code'), findsOneWidget);
    await tester.tap(find.byKey(const Key('otp-resend')));
    await tester.pump();
    expect(auth.sends, 2);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('change number goes back to the phone step', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('otp-change-number')));
    await tester.pump();
    expect(vm.currentStep, RegistrationStep.phoneInput);
  });
}
