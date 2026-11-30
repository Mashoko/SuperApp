import 'package:flutter_test/flutter_test.dart';
import 'package:mvvm_sip_demo/features/home/presentation/widgets/sim_wallet/sim_wallet_data.dart';

const _sec = 1e9; // voice balance arrives in nanoseconds

SimWalletData data({
  bool loading = false,
  String? error,
  String? displayName,
  String? alias = '8644042180',
  String? username = '+263735418014',
  double? voiceNano,
  double? money,
}) =>
    SimWalletData.fromAccount(
      loading: loading,
      error: error,
      displayName: displayName,
      alias: alias,
      username: username,
      voiceBalanceNano: voiceNano,
      moneyBalance: money,
    );

void main() {
  group('phase', () {
    test('loading with nothing known yet is the skeleton', () {
      expect(data(loading: true, alias: null, username: null).phase,
          SimWalletPhase.loading);
    });

    test('a refresh over a known balance keeps showing the card', () {
      expect(data(loading: true, money: 5).phase, SimWalletPhase.ready);
    });

    test('no stored login is the "add a line" state', () {
      expect(data(error: 'No user logged in', alias: null, username: null).phase,
          SimWalletPhase.noLine);
      expect(data(error: 'Invalid credentials', alias: null, username: null).phase,
          SimWalletPhase.noLine);
    });

    test('no balance from either call is an error, never a default "0 min"', () {
      final d = data(error: 'Failed to load account details.');
      expect(d.phase, SimWalletPhase.error);
      expect(d.balanceText, isNull);
      expect(d.errorMessage, 'Failed to load account details.');
    });

    test('error without a server message uses a plain sentence', () {
      expect(data().errorMessage, "We couldn't load your balance.");
    });
  });

  group('balance', () {
    test('money balance wins and is shown in dollars with separators', () {
      final d = data(money: 1234.5, voiceNano: 90 * _sec);
      expect(d.balanceText, r'$1,234.50');
      expect(d.pillText, r'Balance · $1,234.50');
    });

    test('without money balance the voice minutes are the balance', () {
      final d = data(voiceNano: 125 * 60 * _sec);
      expect(d.balanceText, '2 hrs 5 min');
      expect(d.pillText, 'Balance · 2 hrs 5 min');
    });

    test('a real zero is shown and flagged as zero', () {
      final d = data(voiceNano: 0);
      expect(d.balanceText, '0 min');
      expect(d.isZero, isTrue);
      expect(data(money: 0).isZero, isTrue);
      expect(data(money: 0.01).isZero, isFalse);
    });

    test('pill while loading and on error', () {
      expect(data(loading: true, alias: null).pillText, 'Balance · …');
      expect(data().pillText, 'Balance unavailable');
    });
  });

  group('minutes chip', () {
    test('uses the existing chip format', () {
      expect(data(voiceNano: 0).minutesText, 'Minutes · 0 m');
      expect(data(voiceNano: 95 * _sec).minutesText, 'Minutes · 1 m 35 s');
      expect(data(voiceNano: 3725 * _sec).minutesText, 'Minutes · 1 hrs 2 m');
    });

    test('is hidden when the voice balance is unknown', () {
      expect(data(money: 3).minutesText, isNull);
    });
  });

  group('greeting and numbers', () {
    test('greeting prefers the saved name, then the alias, then the MSISDN', () {
      expect(data(displayName: 'Rudo', money: 1).greeting, 'Hello, Rudo');
      expect(data(money: 1).greeting, 'Hello, 864 404 2180');
      expect(data(alias: null, money: 1).greeting, 'Hello, +263 73 541 8014');
    });

    test('a display name that is only a phone number is not used as a name', () {
      expect(data(displayName: '+263735418014', money: 1).greeting,
          'Hello, 864 404 2180');
    });

    test('card shows the alias grouped like a SIM number', () {
      expect(data(money: 1).cardNumber, '864 404 2180');
      expect(data(money: 1).loginNumber, '+263 73 541 8014');
    });

    test('a non-numeric alias (server text like "no exists") is ignored', () {
      final d = data(alias: 'no exists', money: 1);
      expect(d.cardNumber, '+263 73 541 8014');
      expect(d.loginNumber, isNull);
    });
  });

  group('formatters', () {
    test('formatSimNumber groups digits', () {
      expect(formatSimNumber('8644042180'), '864 404 2180');
      expect(formatSimNumber('+263735418014'), '+263 73 541 8014');
      expect(formatSimNumber('263735418014'), '+263 73 541 8014');
      expect(formatSimNumber('12345'), '123 45');
    });
  });
}
