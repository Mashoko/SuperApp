import 'package:intl/intl.dart';

/// Which version of the SIM wallet card to draw.
enum SimWalletPhase { loading, error, noLine, ready }

/// Everything the SIM wallet card and its header show, derived from the
/// account data the dashboard already loads (AccountSummaryViewModel). Pure,
/// so it is unit-tested without gRPC. Nothing here has a made-up default:
/// a value that did not load is null and the card hides or explains it.
class SimWalletData {
  const SimWalletData._({
    required this.phase,
    required this.greeting,
    required this.pillText,
    this.balanceText,
    this.minutesText,
    this.cardNumber,
    this.loginNumber,
    this.isZero = false,
    this.errorMessage,
  });

  factory SimWalletData.fromAccount({
    required bool loading,
    required String? error,
    required String? displayName,
    required String? alias,
    required String? username,
    required double? voiceBalanceNano,
    required double? moneyBalance,
  }) {
    final validAlias = _isNumber(alias) ? alias!.trim() : null;
    final validUser = _isNumber(username) ? username!.trim() : null;

    final String? balanceText;
    final bool isZero;
    if (moneyBalance != null) {
      balanceText = NumberFormat.currency(symbol: r'$', decimalDigits: 2)
          .format(moneyBalance);
      isZero = moneyBalance <= 0;
    } else if (voiceBalanceNano != null) {
      balanceText = formatVoiceBalance(voiceBalanceNano);
      isZero = voiceBalanceNano <= 0;
    } else {
      balanceText = null;
      isZero = false;
    }

    final SimWalletPhase phase;
    if (balanceText != null) {
      phase = SimWalletPhase.ready;
    } else if (error == 'No user logged in' || error == 'Invalid credentials') {
      phase = SimWalletPhase.noLine;
    } else if (loading) {
      phase = SimWalletPhase.loading;
    } else {
      phase = SimWalletPhase.error;
    }

    // Registration may save the phone number as the "name": only a value with
    // letters counts as a name.
    final name = displayName?.trim();
    final hasName = name != null && RegExp(r'[^\d\s+()-]').hasMatch(name);
    final greetingName = hasName
        ? name
        : validAlias != null
            ? formatSimNumber(validAlias)
            : validUser != null
                ? formatSimNumber(validUser)
                : null;

    return SimWalletData._(
      phase: phase,
      greeting: greetingName == null ? 'Hello' : 'Hello, $greetingName',
      pillText: balanceText != null
          ? 'Balance · $balanceText'
          : loading
              ? 'Balance · …'
              : 'Balance unavailable',
      balanceText: balanceText,
      minutesText: voiceBalanceNano == null
          ? null
          : 'Minutes · ${formatVoiceChip(voiceBalanceNano)}',
      cardNumber: validAlias != null
          ? formatSimNumber(validAlias)
          : validUser != null
              ? formatSimNumber(validUser)
              : null,
      loginNumber: validAlias != null && validUser != null
          ? formatSimNumber(validUser)
          : null,
      isZero: isZero,
      errorMessage: phase == SimWalletPhase.error
          ? (error ?? "We couldn't load your balance.")
          : null,
    );
  }

  final SimWalletPhase phase;
  final String greeting;
  final String pillText;

  /// Big figure on the card: dollars, or voice time when there is no money
  /// balance (the same rule the dashboard used before).
  final String? balanceText;
  final String? minutesText;

  /// The alias (calling number); the MSISDN if there is no alias.
  final String? cardNumber;

  /// The MSISDN, shown small when the alias is on the card.
  final String? loginNumber;

  /// A loaded balance that is zero (drives the Top Up emphasis).
  final bool isZero;
  final String? errorMessage;
}

bool _isNumber(String? s) =>
    s != null && RegExp(r'^\+?\d{4,}$').hasMatch(s.trim());

/// "7712345678" -> "771 234 5678"; "+263771112222" -> "+263 77 111 2222".
String formatSimNumber(String raw) {
  final digits = raw.replaceAll(RegExp(r'\D'), '');
  if (digits.startsWith('263') && digits.length == 12) {
    return '+263 ${digits.substring(3, 5)} ${digits.substring(5, 8)} ${digits.substring(8)}';
  }
  if (digits.length == 10) {
    return '${digits.substring(0, 3)} ${digits.substring(3, 6)} ${digits.substring(6)}';
  }
  final out = StringBuffer();
  for (var i = 0; i < digits.length; i += 3) {
    if (i > 0) out.write(' ');
    out.write(digits.substring(i, i + 3 > digits.length ? digits.length : i + 3));
  }
  return out.toString();
}

/// Big-figure format (unchanged from AccountSummaryViewModel.formattedMinutes).
String formatVoiceBalance(double nanoseconds) {
  if (nanoseconds <= 0) return '0 min';
  final d = Duration(microseconds: (nanoseconds / 1000).round());
  if (d.inHours >= 1) {
    return '${d.inHours} hr${d.inHours > 1 ? 's' : ''} '
        '${d.inMinutes.remainder(60)} min';
  }
  if (d.inMinutes >= 1) {
    return '${d.inMinutes} min${d.inMinutes > 1 ? 's' : ''}';
  }
  return '${d.inSeconds} sec';
}

/// Chip format (unchanged from the dashboard's previous "Minutes · …" chip).
String formatVoiceChip(double nanoseconds) {
  if (nanoseconds <= 0) return '0 m';
  final d = Duration(microseconds: (nanoseconds / 1000).round());
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  final s = d.inSeconds.remainder(60);
  if (h > 0) return '$h hrs $m m';
  return '$m m $s s';
}
