import 'package:flutter/services.dart';

/// Length of the verification code Afri Com sends.
const int otpLength = 6;

/// Pulls the code out of whatever was typed or pasted: "107776", "107 776",
/// "107-776" or a whole message such as "Your SuperApp code is 107776".
/// Returns at most [otpLength] digits.
String extractOtp(String raw) {
  // A standalone six-digit group (optionally split in two by a space or dash)
  // wins, so a pasted message with a phone number in it still yields the code.
  final grouped = RegExp(r'(?<!\d)(\d{3})[ \-]?(\d{3})(?!\d)').allMatches(raw);
  for (final m in grouped) {
    final code = '${m.group(1)}${m.group(2)}';
    if (code.length == otpLength) return code;
  }
  final digits = raw.replaceAll(RegExp(r'\D'), '');
  return digits.length > otpLength ? digits.substring(0, otpLength) : digits;
}

/// Keeps the OTP field to digits only and at most [otpLength] of them, and
/// turns a pasted message into just its code.
class OtpInputFormatter extends TextInputFormatter {
  const OtpInputFormatter();

  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    final code = extractOtp(newValue.text);
    if (code == newValue.text) return newValue;
    return TextEditingValue(
      text: code,
      selection: TextSelection.collapsed(offset: code.length),
    );
  }
}

/// "+263771234567" -> "+263 77 ••• 4567": enough to recognise the number.
String maskPhone(String normalized) {
  final digits = normalized.replaceAll(RegExp(r'\D'), '');
  if (digits.startsWith('263') && digits.length == 12) {
    return '+263 ${digits.substring(3, 5)} ••• ${digits.substring(8)}';
  }
  if (digits.length <= 4) return normalized;
  return '${'•' * (digits.length - 4)}${digits.substring(digits.length - 4)}';
}
