import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mvvm_sip_demo/core/services/otp_auth_service.dart';
import 'package:mvvm_sip_demo/features/registration/domain/usecases/register_user.dart';
import 'package:mvvm_sip_demo/features/registration/presentation/viewmodels/registration_viewmodel.dart';
import 'package:sip_ua/sip_ua.dart';

import 'registration_fakes.dart';

void main() {
  late FakeAuth auth;
  late FakeRepo repo;
  late DateTime now;
  late RegistrationViewModel vm;

  setUp(() async {
    auth = FakeAuth();
    repo = FakeRepo();
    now = DateTime(2026, 11, 30, 12);
    vm = RegistrationViewModel(
      RegisterUser(repo),
      auth,
      FakeUsersClient(),
      SIPUAHelper(),
      clock: () => now,
    );
    await vm.sendOtp('0771234567');
  });

  tearDown(() => vm.dispose());

  test('sending the code moves to the OTP step and shows the masked number', () {
    expect(vm.currentStep, RegistrationStep.otpInput);
    expect(vm.maskedPhone, '+263 77 ••• 4567');
  });

  test('fewer than six digits never verifies', () async {
    for (final partial in ['1', '10', '107', '1077', '10777']) {
      await vm.submitOtp(partial);
    }
    expect(auth.verified, isEmpty);
  });

  test('the sixth digit verifies once, even if submitted repeatedly', () async {
    auth.gate = Completer();
    final first = vm.submitOtp('107776');
    expect(vm.isVerifying, isTrue);
    // Rebuilds / duplicate events while the request is in flight.
    await vm.submitOtp('107776');
    await vm.submitOtp('107776');
    auth.gate!.complete(const OtpVerifyResult.failed(OtpFailure.invalid));
    await first;
    expect(auth.verified, ['107776']);
  });

  test('a wrong code shows the friendly message and is not resent unchanged', () async {
    await vm.submitOtp('111111');
    expect(vm.errorMessage, RegistrationViewModel.msgInvalid);
    expect(vm.isVerifying, isFalse);
    await vm.submitOtp('111111');
    expect(auth.verified, ['111111']);

    // An edited code is checked.
    await vm.submitOtp('111112');
    expect(auth.verified, ['111111', '111112']);
  });

  test('an expired code says so', () async {
    auth.next = const OtpVerifyResult.failed(OtpFailure.expired);
    await vm.submitOtp('222222');
    expect(vm.errorMessage, RegistrationViewModel.msgExpired);
  });

  test('a network failure allows the same code to be retried', () async {
    auth.next = const OtpVerifyResult.failed(OtpFailure.network);
    await vm.submitOtp('333333');
    expect(vm.errorMessage, RegistrationViewModel.msgNetwork);
    await vm.submitOtp('333333');
    expect(auth.verified, ['333333', '333333']);
  });

  test('a lost session asks for a new code', () async {
    auth.next = const OtpVerifyResult.failed(OtpFailure.noSession);
    await vm.submitOtp('444444');
    expect(vm.errorMessage, RegistrationViewModel.msgNoSession);
  });

  test('a correct code continues to the existing line setup', () async {
    auth.next = const OtpVerifyResult.verified({'username': '+263771234567', 'password': 'p'});
    await vm.submitOtp('555555');
    expect(vm.otpVerified, isTrue);
    expect(vm.currentStep, RegistrationStep.registering);
    expect(repo.registers, 1);
    // No further checks once verified.
    await vm.submitOtp('555556');
    expect(auth.verified, ['555555']);
  });

  test('resend waits for the cooldown, then sends one new code', () async {
    expect(auth.sends, 1);
    expect(vm.resendWait, RegistrationViewModel.resendCooldown);
    await vm.resendOtp();
    expect(auth.sends, 1, reason: 'still cooling down');

    now = now.add(const Duration(seconds: 59));
    expect(vm.resendWait, const Duration(seconds: 1));
    now = now.add(const Duration(seconds: 1));
    expect(vm.resendWait, Duration.zero);
    await vm.resendOtp();
    expect(auth.sends, 2);
    expect(vm.resendWait, RegistrationViewModel.resendCooldown);
  });

  test('after a resend, a previously rejected code may be tried again', () async {
    await vm.submitOtp('111111');
    now = now.add(RegistrationViewModel.resendCooldown);
    await vm.resendOtp();
    await vm.submitOtp('111111');
    expect(auth.verified, ['111111', '111111']);
  });

  test('change number returns to the phone step and clears the session', () async {
    await vm.submitOtp('111111');
    vm.reset();
    expect(vm.currentStep, RegistrationStep.phoneInput);
    expect(vm.errorMessage, isNull);
    expect(vm.maskedPhone, isNull);
  });
}
