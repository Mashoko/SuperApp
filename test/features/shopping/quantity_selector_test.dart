import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/views/widgets/quantity_selector.dart';

void main() {
  Widget host(QuantitySelector child) => MaterialApp(home: Scaffold(body: Center(child: child)));

  testWidgets('out of stock shows a label instead of Add', (tester) async {
    var added = 0;
    await tester.pumpWidget(host(QuantitySelector(quantity: 0, maxQuantity: 0, onAdd: () => added++, onRemove: () {}, onIncrement: () {})));
    expect(find.text('Out of stock'), findsOneWidget);
    expect(find.text('Add'), findsNothing);
    await tester.tap(find.text('Out of stock'));
    expect(added, 0);
  });

  testWidgets('plus stops at the stock', (tester) async {
    var increments = 0;
    await tester.pumpWidget(host(QuantitySelector(quantity: 2, maxQuantity: 2, onAdd: () {}, onRemove: () {}, onIncrement: () => increments++)));
    await tester.tap(find.byIcon(Icons.add));
    expect(increments, 0);
    await tester.pumpWidget(host(QuantitySelector(quantity: 1, maxQuantity: 2, onAdd: () {}, onRemove: () {}, onIncrement: () => increments++)));
    await tester.tap(find.byIcon(Icons.add));
    expect(increments, 1);
  });

  testWidgets('no known limit behaves as before', (tester) async {
    var added = 0;
    await tester.pumpWidget(host(QuantitySelector(quantity: 0, onAdd: () => added++, onRemove: () {}, onIncrement: () {})));
    await tester.tap(find.text('Add'));
    expect(added, 1);
  });
}
