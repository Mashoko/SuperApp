import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvvm_sip_demo/features/kyc/presentation/kyc_form_view.dart';
import 'package:mvvm_sip_demo/features/kyc/presentation/kyc_form_viewmodel.dart';
import 'package:mvvm_sip_demo/features/kyc/presentation/kyc_intro_view.dart';
import 'package:mvvm_sip_demo/features/kyc/presentation/widgets/kyc_step_indicator.dart';

import 'kyc_test_fakes.dart';

void main() {
  late FakeKycController controller;
  late KycFormViewModel vm;

  setUp(() {
    controller = FakeKycController(kycStatus(status: 'NOT_STARTED'));
    vm = KycFormViewModel(FakeKycService(), controller);
  });

  tearDown(() {
    vm.dispose();
    controller.dispose();
  });

  Future<void> pump(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(useMaterial3: true),
      home: KycIntroView(viewModel: vm),
    ));
    await tester.pumpAndSettle();
  }

  for (final size in const [Size(375, 812), Size(768, 1024), Size(1280, 800)]) {
    testWidgets('lists what to bring and the 5 steps at ${size.width.round()}',
        (tester) async {
      await pump(tester, size);
      expect(tester.takeException(), isNull);
      expect(find.text('Your national ID card or passport'), findsOneWidget);
      expect(find.text('Your home address'), findsOneWidget);
      await tester.scrollUntilVisible(find.text(kycStepLabels.last), 200);
      for (final label in kycStepLabels) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.byKey(const Key('kyc-intro-start')), findsOneWidget);
    });
  }

  testWidgets('start replaces the intro with the form', (tester) async {
    await pump(tester, const Size(375, 812));
    await tester.tap(find.byKey(const Key('kyc-intro-start')));
    await tester.pumpAndSettle();
    expect(find.byType(KycFormView), findsOneWidget);
    expect(find.byType(KycIntroView), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
