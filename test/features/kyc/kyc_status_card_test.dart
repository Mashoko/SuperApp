import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvvm_sip_demo/features/kyc/presentation/kyc_card_content.dart';
import 'package:mvvm_sip_demo/features/kyc/presentation/kyc_labels.dart';
import 'package:mvvm_sip_demo/features/kyc/presentation/widgets/kyc_status_card.dart';

import 'kyc_test_fakes.dart';

const _deadline = '2026-12-31T00:00:00.000Z';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  group('kycCardContent', () {
    test('loading, error and signed out', () {
      expect(kycCardContent(null), same(kycCardLoading));
      final err = kycCardContent(null, error: 'boom');
      expect(err.target, KycCardTarget.retry);
      expect(err.statusLabel, "Couldn't load");
      final out = kycCardContent(null, signedOut: true);
      expect(out.target, KycCardTarget.status);
      expect(out.actionLabel, 'Sign in again');
    });

    test('every state uses plain words, never a raw code', () {
      for (final s in [
        'NOT_STARTED',
        'IN_PROGRESS',
        'PENDING_REVIEW',
        'REQUIRES_CORRECTION',
        'APPROVED',
        'REJECTED',
        'EXPIRED',
        'RESTRICTED',
      ]) {
        final c = kycCardContent(kycStatus(status: s));
        expect(c.statusLabel, isNot(contains('_')), reason: s);
        expect(c.statusLabel, kycStatusLabel(s), reason: s);
        expect(c.message, isNot(contains('_')), reason: s);
      }
    });

    test('not started goes to the intro first', () {
      final c = kycCardContent(kycStatus(status: 'NOT_STARTED'));
      expect(c.target, KycCardTarget.start);
      expect(c.actionLabel, 'Start verification');
    });

    test('not launched: neutral tone and no deadline', () {
      final c = kycCardContent(kycStatus(
          status: 'NOT_STARTED', launched: false, deadline: _deadline));
      expect(c.tone, KycTone.neutral);
      expect(c.deadline, isNull);
    });

    test('launched: action tone and a deadline', () {
      final c =
          kycCardContent(kycStatus(status: 'NOT_STARTED', deadline: _deadline));
      expect(c.tone, KycTone.action);
      expect(c.deadline, startsWith('Complete by '));
    });

    test('in progress shows progress and items left', () {
      final c = kycCardContent(kycStatus(
          status: 'IN_PROGRESS',
          progress: 60,
          outstanding: ['documents.id_front', 'documents.id_back']));
      expect(c.progress, 60);
      expect(c.message, contains('60% done'));
      expect(c.message, contains('2 items left'));
      expect(c.target, KycCardTarget.form);
    });

    test('pending review and approved lead to the status page', () {
      final pending = kycCardContent(kycStatus(status: 'PENDING_REVIEW'));
      expect(pending.tone, KycTone.info);
      expect(pending.target, KycCardTarget.status);
      final ok = kycCardContent(kycStatus(status: 'APPROVED'));
      expect(ok.tone, KycTone.success);
      expect(ok.target, KycCardTarget.status);
    });

    test("the reviewer's words come through", () {
      final fix = kycCardContent(kycStatus(
          status: 'REQUIRES_CORRECTION',
          correctionNotes: 'The back photo is blurry.'));
      expect(fix.reason, 'The back photo is blurry.');
      expect(fix.target, KycCardTarget.form);
      final no = kycCardContent(
          kycStatus(status: 'REJECTED', rejectionReason: 'Name mismatch.'));
      expect(no.reason, 'Name mismatch.');
      expect(no.tone, KycTone.danger);
    });

    test('restricted resumes the form when started, else the intro', () {
      expect(kycCardContent(kycStatus(status: 'RESTRICTED')).target,
          KycCardTarget.start);
      expect(
          kycCardContent(kycStatus(status: 'RESTRICTED', progress: 40)).target,
          KycCardTarget.form);
    });
  });

  group('kycToneColor', () {
    for (final b in Brightness.values) {
      test('every tone is readable on the card (${b.name})', () {
        final card =
            b == Brightness.dark ? const Color(0xFF1C1C26) : Colors.white;
        for (final t in KycTone.values) {
          expect(_contrast(kycToneColor(t, b), card), greaterThanOrEqualTo(4.5),
              reason: t.name);
        }
      });
    }
  });

  group('KycStatusCard', () {
    Future<KycCardTarget?> pump(WidgetTester tester, KycCardContent c) async {
      KycCardTarget? tapped;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: KycStatusCard(content: c, onAction: (t) => tapped = t),
        ),
      ));
      await tester.tap(find.byKey(const Key('kyc-card-action')));
      return tapped;
    }

    testWidgets('shows status, message and action, and reports the target',
        (tester) async {
      final c = kycCardContent(kycStatus(status: 'NOT_STARTED'));
      final tapped = await pump(tester, c);
      expect(find.textContaining('Status: '), findsOneWidget);
      expect(find.text(c.message), findsOneWidget);
      expect(find.text('Start verification'), findsOneWidget);
      expect(tapped, KycCardTarget.start);
      expect(find.byKey(const Key('kyc-card-reason')), findsNothing);
    });

    testWidgets('shows the reviewer box and a progress bar', (tester) async {
      await pump(
          tester,
          kycCardContent(kycStatus(
              status: 'REQUIRES_CORRECTION',
              correctionNotes: 'Retake the front photo.')));
      expect(find.byKey(const Key('kyc-card-reason')), findsOneWidget);
      expect(find.text('Retake the front photo.'), findsOneWidget);

      await pump(tester,
          kycCardContent(kycStatus(status: 'IN_PROGRESS', progress: 40)));
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
    });

    testWidgets('the action is a large touch target', (tester) async {
      await pump(tester, kycCardLoading);
      expect(tester.getSize(find.byKey(const Key('kyc-card-action'))).height,
          greaterThanOrEqualTo(48));
    });
  });
}
