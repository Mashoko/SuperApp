import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvvm_sip_demo/features/kyc/data/kyc_service.dart';
import 'package:mvvm_sip_demo/features/kyc/presentation/kyc_labels.dart';
import 'package:mvvm_sip_demo/features/kyc/presentation/kyc_notifications_view.dart';

import 'kyc_test_fakes.dart';

const unreadDot = ValueKey('kyc-unread-dot');
const chevron = ValueKey('kyc-note-chevron');
final _medium = List.generate(20, (w) => 'w$w').join(' ');
final _now = DateTime.utc(2026, 12, 3, 12);

// About 2,000 words with paragraph breaks.
final _long =
    List.generate(20, (p) => List.generate(100, (w) => 'word$w').join(' '))
        .join('\n\n');

void main() {
  late FakeKycService service;

  setUp(() => service = FakeKycService());

  Future<void> pump(WidgetTester tester,
      {Size size = const Size(375, 800), bool dark = false}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(
          useMaterial3: true,
          brightness: dark ? Brightness.dark : Brightness.light),
      home: KycNotificationsView(service: service, clock: () => _now),
    ));
    await tester.pumpAndSettle();
  }

  Text bodyText(WidgetTester tester, String id) =>
      tester.widget<Text>(find.byKey(ValueKey('kyc-note-body-$id')));

  testWidgets('shows a spinner while loading', (tester) async {
    service.listGate = Completer<void>();
    tester.view.physicalSize = const Size(375, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester
        .pumpWidget(MaterialApp(home: KycNotificationsView(service: service)));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    service.listGate!.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('empty list says you are all caught up', (tester) async {
    await pump(tester);
    expect(find.text("You're all caught up"), findsOneWidget);
    expect(find.textContaining('No new updates'), findsOneWidget);
  });

  testWidgets('error shows the message and retries', (tester) async {
    service.listError = KycApiException(0, 'You are offline.');
    await pump(tester);
    expect(find.text('You are offline.'), findsOneWidget);
    service.listError = null;
    service.notificationPages[1] = (
      items: [kycNote('a', title: 'Details received')],
      unread: 1,
      totalPages: 1,
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Try again'));
    await tester.pumpAndSettle();
    expect(find.text('Details received'), findsOneWidget);
    expect(service.listCalls, [1, 1]);
  });

  testWidgets('lists items with local dates and an unread dot', (tester) async {
    service.notificationPages[1] = (
      items: [
        kycNote('a', title: 'Needs a correction'),
        kycNote('b', title: 'Details received', read: true),
      ],
      unread: 1,
      totalPages: 1,
    );
    await pump(tester);
    expect(find.text('Needs a correction'), findsOneWidget);
    expect(find.text('Details received'), findsOneWidget);
    expect(find.text('20 November 2026'), findsNWidgets(2));
    expect(find.byKey(unreadDot), findsOneWidget);
  });

  testWidgets('tapping an unread item marks it read', (tester) async {
    service.notificationPages[1] = (
      items: [kycNote('a', title: 'Needs a correction')],
      unread: 1,
      totalPages: 1
    );
    await pump(tester);
    await tester.tap(find.text('Needs a correction'));
    await tester.pumpAndSettle();
    expect(service.markReadCalls, ['a']);
    expect(find.byKey(unreadDot), findsNothing);
    await tester.tap(find.text('Needs a correction'));
    await tester.pumpAndSettle();
    expect(service.markReadCalls, ['a'], reason: 'already read');
  });

  testWidgets('a failed mark-read puts the dot back', (tester) async {
    service.notificationPages[1] = (
      items: [kycNote('a', title: 'Needs a correction')],
      unread: 1,
      totalPages: 1
    );
    service.markReadError = KycApiException(0, 'You are offline.');
    service.markReadGate = Completer<void>();
    await pump(tester);
    await tester.tap(find.text('Needs a correction'));
    await tester.pump();
    expect(find.byKey(unreadDot), findsNothing, reason: 'optimistic');
    service.markReadGate!.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(unreadDot), findsOneWidget);
  });

  testWidgets('loads the next page at the end of the list', (tester) async {
    service.notificationPages[1] = (
      items: [for (var i = 0; i < 12; i++) kycNote('p1-$i', title: 'First $i')],
      unread: 0,
      totalPages: 2,
    );
    service.notificationPages[2] =
        (items: [kycNote('p2', title: 'Last one')], unread: 0, totalPages: 2);
    await pump(tester);
    await tester.scrollUntilVisible(find.text('Last one'), 300);
    expect(find.text('Last one'), findsOneWidget);
    expect(service.listCalls, [1, 2]);
  });

  testWidgets('a failed next page offers a retry', (tester) async {
    service.notificationPages[1] = (
      items: [kycNote('a', title: 'First')],
      unread: 0,
      totalPages: 2,
    );
    service.notificationPages[2] =
        (items: [kycNote('b', title: 'Second')], unread: 0, totalPages: 2);
    service.listGate = null;
    await pump(tester);
    // Page 2 loaded automatically; make a fresh view whose page 2 fails.
    service.listCalls.clear();
    await tester.pumpWidget(const SizedBox());
    final failing = _FailOnPage2(service);
    await tester
        .pumpWidget(MaterialApp(home: KycNotificationsView(service: failing)));
    await tester.pumpAndSettle();
    expect(find.text('First'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Try again'), findsOneWidget);
    failing.fail = false;
    await tester.tap(find.widgetWithText(TextButton, 'Try again'));
    await tester.pumpAndSettle();
    expect(find.text('Second'), findsOneWidget);
  });

  testWidgets('pull to refresh reloads the first page', (tester) async {
    service.notificationPages[1] =
        (items: [kycNote('a', title: 'First')], unread: 0, totalPages: 1);
    await pump(tester);
    await tester.fling(find.text('First'), const Offset(0, 400), 1000);
    await tester.pumpAndSettle();
    expect(service.listCalls, [1, 1]);
  });

  testWidgets(
      'a refresh that fails during load-more does not strand the footer',
      (tester) async {
    service.notificationPages[1] =
        (items: [kycNote('a', title: 'First')], unread: 0, totalPages: 2);
    service.notificationPages[2] =
        (items: [kycNote('b', title: 'Second')], unread: 0, totalPages: 2);
    final page2 = Completer<void>();
    service.pageGates[2] = page2;
    tester.view.physicalSize = const Size(375, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester
        .pumpWidget(MaterialApp(home: KycNotificationsView(service: service)));
    await tester.pump();
    await tester.pump();
    expect(service.listCalls, [1, 2], reason: 'page 2 is in flight');

    // Pull to refresh while that first page 2 request hangs; the refresh
    // fails. Later page 2 requests are not gated.
    service.pageGates.remove(2);
    service.listError = KycApiException(0, 'You are offline.');
    unawaited(tester
        .state<RefreshIndicatorState>(find.byType(RefreshIndicator))
        .show());
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(service.listCalls.where((p) => p == 1).length, 2);
    // The footer restarted load-more, which failed and now offers a retry
    // instead of spinning forever.
    expect(find.widgetWithText(TextButton, 'Try again'), findsOneWidget);

    service.listError = null;
    page2.complete();
    await tester.tap(find.widgetWithText(TextButton, 'Try again'));
    await tester.pumpAndSettle();
    expect(find.text('Second'), findsOneWidget);
  });

  testWidgets('a long message shows a two-line preview and opens in place',
      (tester) async {
    service.notificationPages[1] = (
      items: [kycNote('a', title: 'KYC needs a correction', body: _long)],
      unread: 1,
      totalPages: 1,
    );
    await pump(tester);
    expect(bodyText(tester, 'a').maxLines, 2);
    expect(bodyText(tester, 'a').overflow, TextOverflow.ellipsis);
    final collapsed = tester.getSize(find.byKey(const ValueKey('kyc-note-a')));
    expect(collapsed.height, lessThan(160), reason: 'compact at any length');
    expect(find.byKey(chevron), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('kyc-note-a')));
    await tester.pumpAndSettle();
    expect(bodyText(tester, 'a').maxLines, isNull);
    expect(bodyText(tester, 'a').data, _long, reason: 'line breaks kept');
    expect(service.markReadCalls, ['a']);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('KYC needs a correction'));
    await tester.pumpAndSettle();
    expect(bodyText(tester, 'a').maxLines, 2);
    expect(service.markReadCalls, ['a'], reason: 'read once');
  });

  testWidgets('a short message has no chevron and only marks read',
      (tester) async {
    service.notificationPages[1] = (
      items: [kycNote('a', title: 'You are verified', body: 'Approved.')],
      unread: 1,
      totalPages: 1,
    );
    await pump(tester);
    expect(find.byKey(chevron), findsNothing);
    await tester.tap(find.text('You are verified'));
    await tester.pumpAndSettle();
    expect(service.markReadCalls, ['a']);
    expect(bodyText(tester, 'a').maxLines, 2);
  });

  testWidgets('cards open independently and stay open after a refresh',
      (tester) async {
    service.notificationPages[1] = (
      items: [
        kycNote('a', title: 'First', body: _medium, read: true),
        kycNote('b', title: 'Second', body: _medium, read: true),
      ],
      unread: 0,
      totalPages: 1,
    );
    await pump(tester);
    await tester.tap(find.text('First'));
    await tester.pumpAndSettle();
    expect(bodyText(tester, 'a').maxLines, isNull);
    expect(bodyText(tester, 'b').maxLines, 2);

    // A new update arrives on top; the open card stays open.
    service.notificationPages[1] = (
      items: [
        kycNote('c', title: 'Newest', body: 'Hello.'),
        kycNote('a', title: 'First', body: _medium, read: true),
        kycNote('b', title: 'Second', body: _medium, read: true),
      ],
      unread: 1,
      totalPages: 1,
    );
    await tester.fling(find.byType(ListView), const Offset(0, 400), 1000);
    await tester.pumpAndSettle();
    expect(find.text('Newest'), findsOneWidget);
    expect(bodyText(tester, 'a').maxLines, isNull);
  });

  group('kycWhenShort', () {
    String hm(DateTime d) => '${d.hour}:${d.minute.toString().padLeft(2, '0')}';
    final now = DateTime(2026, 12, 3, 15);
    test('today shows the time', () {
      expect(kycWhenShort(DateTime(2026, 12, 3, 9, 5), now, hm), '9:05');
    });
    test('yesterday, then the weekday, then the date', () {
      expect(kycWhenShort(DateTime(2026, 12, 2, 23), now, hm), 'Yesterday');
      expect(kycWhenShort(DateTime(2026, 11, 30, 8), now, hm), 'Monday');
      expect(
          kycWhenShort(DateTime(2026, 11, 20, 8), now, hm), '20 November 2026');
    });
  });

  for (final size in const [Size(375, 700), Size(768, 1024), Size(1280, 800)]) {
    testWidgets('no overflow at ${size.width.toInt()} wide', (tester) async {
      service.notificationPages[1] = (
        items: [
          kycNote('a',
              title: 'Your verification needs a correction before the deadline',
              body:
                  'Please upload a clearer proof of residence dated within the last three months.'),
          kycNote('b', title: 'Long', body: _long),
        ],
        unread: 1,
        totalPages: 1,
      );
      await pump(tester, size: size, dark: true);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Long'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}

class _FailOnPage2 implements KycService {
  _FailOnPage2(this._inner);

  final FakeKycService _inner;
  bool fail = true;

  @override
  Future<KycNotificationPage> listNotifications({int page = 1}) {
    if (page == 2 && fail) {
      return Future.error(KycApiException(0, 'You are offline.'));
    }
    return _inner.listNotifications(page: page);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
