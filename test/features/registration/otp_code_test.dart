import 'package:flutter_test/flutter_test.dart';
import 'package:mvvm_sip_demo/features/registration/presentation/otp_code.dart';

void main() {
  group('extractOtp', () {
    test('keeps typed digits up to six', () {
      expect(extractOtp('1'), '1');
      expect(extractOtp('10777'), '10777');
      expect(extractOtp('107776'), '107776');
      expect(extractOtp('1077761'), '107776');
    });

    test('accepts a code split by a space or dash', () {
      expect(extractOtp('107 776'), '107776');
      expect(extractOtp('107-776'), '107776');
    });

    test('finds the code in a pasted WhatsApp message', () {
      expect(extractOtp('Your SuperApp verification code is 107776. Do not share it.'),
          '107776');
      expect(extractOtp('*107776* is your verification code. For your security, do not share this code.'),
          '107776');
    });

    test('ignores phone numbers around the code', () {
      expect(extractOtp('Code 107776 for +263771234567'), '107776');
    });

    test('drops letters and symbols', () {
      expect(extractOtp('1a0b7'), '107');
      expect(extractOtp(''), '');
    });
  });

  test('OtpInputFormatter turns a paste into just the code', () {
    const f = OtpInputFormatter();
    final out = f.formatEditUpdate(
      TextEditingValue.empty,
      const TextEditingValue(text: 'Your code is 107 776'),
    );
    expect(out.text, '107776');
    expect(out.selection.baseOffset, 6);
  });

  test('maskPhone shows the prefix and last four digits only', () {
    expect(maskPhone('+263771234567'), '+263 77 ••• 4567');
    expect(maskPhone('5551234'), '•••1234');
  });
}
