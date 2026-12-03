import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvvm_sip_demo/features/home/presentation/widgets/home_top_bar.dart';
import 'package:mvvm_sip_demo/features/home/presentation/widgets/sim_wallet/sim_wallet_card.dart';
import 'package:mvvm_sip_demo/features/home/presentation/widgets/sim_wallet/sim_wallet_data.dart';

const _sec = 1e9;

SimWalletData _data({
  bool loading = false,
  String? error,
  String? alias = '7712345678',
  String? username = '+263771112222',
  double? voiceNano,
  double? money,
}) =>
    SimWalletData.fromAccount(
      loading: loading,
      error: error,
      displayName: null,
      alias: alias,
      username: username,
      voiceBalanceNano: voiceNano,
      moneyBalance: money,
    );

class _Taps {
  int topUp = 0, manage = 0, retry = 0, addLine = 0;
}

Future<_Taps> _pump(WidgetTester tester, SimWalletData data,
    {double width = 390, bool reduceMotion = false}) async {
  final taps = _Taps();
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(size: Size(width, 900), disableAnimations: reduceMotion),
      child: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: SimWalletCard(
            data: data,
            onTopUp: () => taps.topUp++,
            onManageAccount: () => taps.manage++,
            onRetry: () => taps.retry++,
            onAddLine: () => taps.addLine++,
          ),
        ),
      ),
    ),
  ));
  await tester.pump();
  return taps;
}

void main() {
  testWidgets('ready: shows the bound balance, number and minutes, and both buttons work',
      (tester) async {
    final taps = await _pump(tester, _data(money: 12.5, voiceNano: 95 * _sec));

    expect(find.text(r'$12.50'), findsOneWidget);
    expect(find.text('771 234 5678'), findsOneWidget);
    expect(find.text('Login +263 77 111 2222'), findsOneWidget);
    expect(find.text('Minutes · 1 m 35 s'), findsOneWidget);
    expect(find.text('Wallet balance'), findsOneWidget);
    // No hard-coded design values, and no fake data chip.
    expect(find.textContaining('8644042180'), findsNothing);
    expect(find.textContaining('864 404 2180'), findsNothing);
    expect(find.textContaining('add a bundle'), findsNothing);

    await tester.tap(find.byKey(const Key('sim-card-top-up')));
    await tester.tap(find.byKey(const Key('sim-card-manage')));
    expect(taps.topUp, 1);
    expect(taps.manage, 1);
  });

  testWidgets('minutes chip is hidden when the voice balance is unknown', (tester) async {
    await _pump(tester, _data(money: 3));
    expect(find.textContaining('Minutes ·'), findsNothing);
  });

  testWidgets('loading: skeleton with the same minimum height, no text values',
      (tester) async {
    await _pump(tester, _data(loading: true, alias: null, username: null));
    expect(find.byKey(const Key('sim-card-loading')), findsOneWidget);
    expect(find.textContaining(r'$'), findsNothing);
    expect(find.textContaining('min'), findsNothing);
    final shell = tester.getSize(find.byType(SimWalletCard));
    expect(shell.height, greaterThanOrEqualTo(280));
  });

  testWidgets('loading and ready have the same height (no layout shift)', (tester) async {
    await _pump(tester, _data(loading: true, alias: null, username: null));
    final loadingSize = tester.getSize(find.byType(SimWalletCard));
    await _pump(tester, _data(money: 5));
    final readySize = tester.getSize(find.byType(SimWalletCard));
    expect(loadingSize.height, readySize.height);
  });

  testWidgets('error: message on the card and Retry calls back', (tester) async {
    final taps = await _pump(tester, _data(error: 'Failed to load account details.'));
    expect(find.byKey(const Key('sim-card-error')), findsOneWidget);
    expect(find.text('Failed to load account details.'), findsOneWidget);
    expect(find.text('0 min'), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, 'Retry'));
    expect(taps.retry, 1);
  });

  testWidgets('no line: "Get a SIM / Add a line" opens onboarding', (tester) async {
    final taps = await _pump(
        tester, _data(error: 'No user logged in', alias: null, username: null));
    expect(find.byKey(const Key('sim-card-no-line')), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Get a SIM / Add a line'));
    expect(taps.addLine, 1);
  });

  testWidgets('zero balance pulses Top Up; reduce motion keeps it still', (tester) async {
    await _pump(tester, _data(voiceNano: 0));
    expect(find.text('0 min'), findsOneWidget);
    double scale() => tester
        .widget<Transform>(find.ancestor(
            of: find.byKey(const Key('sim-card-top-up')), matching: find.byType(Transform)).first)
        .transform
        .getMaxScaleOnAxis();
    await tester.pump(const Duration(milliseconds: 550));
    expect(scale(), greaterThan(1.0));

    await _pump(tester, _data(voiceNano: 0), reduceMotion: true);
    await tester.pump(const Duration(milliseconds: 550));
    expect(scale(), 1.0);

    await _pump(tester, _data(money: 10));
    await tester.pump(const Duration(milliseconds: 550));
    expect(scale(), 1.0);
  });

  testWidgets('fluid under 390 and capped at 420 on wide screens', (tester) async {
    await _pump(tester, _data(money: 1234567.89, voiceNano: 60 * _sec), width: 320);
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(SimWalletCard)).width, lessThanOrEqualTo(288));

    await _pump(tester, _data(money: 5), width: 1280);
    final card = find.descendant(of: find.byType(SimWalletCard), matching: find.byType(ClipPath));
    expect(tester.getSize(card).width, 420);
  });

  testWidgets('buttons are at least 44px tall', (tester) async {
    await _pump(tester, _data(money: 5));
    expect(tester.getSize(find.byKey(const Key('sim-card-top-up'))).height,
        greaterThanOrEqualTo(44));
    expect(tester.getSize(find.byKey(const Key('sim-card-manage'))).height,
        greaterThanOrEqualTo(44));
  });

  group('HomeTopBar', () {
    Future<List<String>> pumpBar(WidgetTester tester, {int count = 0}) async {
      final calls = <String>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: HomeTopBar(
            greeting: 'Hello, Rudo',
            walletChipLabel: r'Balance · $12.50',
            notificationCount: count,
            onNotificationsTap: () => calls.add('bell'),
            onAvatarTap: () => calls.add('profile'),
          ),
        ),
      ));
      return calls;
    }

    testWidgets('shows the bound greeting and pill; bell and profile call back',
        (tester) async {
      final calls = await pumpBar(tester);
      expect(find.text('Hello, Rudo'), findsOneWidget);
      expect(find.text(r'Balance · $12.50'), findsOneWidget);
      expect(find.byKey(const Key('home-bell-badge')), findsNothing);
      await tester.tap(find.byKey(const Key('home-bell')));
      await tester.tap(find.byKey(const Key('home-profile')));
      expect(calls, ['bell', 'profile']);
      expect(tester.getSize(find.byKey(const Key('home-bell'))), const Size(44, 44));
      expect(tester.getSize(find.byKey(const Key('home-profile'))), const Size(52, 52));
    });

    testWidgets('unread badge and screen-reader label', (tester) async {
      await pumpBar(tester, count: 12);
      expect(find.text('9+'), findsOneWidget);
      expect(find.bySemanticsLabel('Notifications, 12 unread'), findsOneWidget);
    });
  });
}
