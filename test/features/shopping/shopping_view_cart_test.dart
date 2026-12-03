import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/viewmodels/shopping_viewmodel.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/views/shopping_view.dart';
import 'package:mvvm_sip_demo/models/shopping/banner.dart' as shopping_banner;
import 'package:mvvm_sip_demo/models/shopping/product.dart';
import 'package:mvvm_sip_demo/services/shopping_service.dart';
import 'package:provider/provider.dart';

/// Serves a fixed cart. Every other call the Shop screen makes on open
/// returns an empty result.
class _CartService implements ShoppingService {
  _CartService(this.cart);
  final Map<String, dynamic> cart;

  @override
  Future<Map<String, dynamic>> fetchCart(String userId) async => cart;

  @override
  Future<({List<Product> products, int totalPages, bool ok})> fetchProducts(
          {int page = 1, int limit = 10, String? category, String? search}) async =>
      (products: <Product>[], totalPages: 1, ok: true);

  @override
  Future<List<String>> fetchCategories() async => <String>[];

  @override
  Future<List<shopping_banner.Banner>> fetchBanners() async =>
      <shopping_banner.Banner>[];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<ShoppingViewModel> _pumpShop(
    WidgetTester tester, Map<String, dynamic> cart) async {
  final vm = ShoppingViewModel(_CartService(cart));
  await vm.loadCart('user-1');
  await tester.pumpWidget(
    ChangeNotifierProvider<ShoppingViewModel>.value(
      value: vm,
      child: const MaterialApp(home: ShoppingView()),
    ),
  );
  await tester.pump();
  return vm;
}

void main() {
  // JSON decodes a whole-number total such as 5 or 0 as an int, not a
  // double. The checkout bar used `as double?`, threw, and Flutter's error
  // box covered the whole Shop screen in red.
  testWidgets('a whole-number cart total renders the checkout bar',
      (tester) async {
    await _pumpShop(tester, {'item_count': 1, 'total': 5, 'items': []});

    expect(tester.takeException(), isNull);
    expect(find.text('\$5.00'), findsOneWidget);
    expect(find.text('Checkout'), findsOneWidget);
  });

  testWidgets('a decimal cart total still renders', (tester) async {
    await _pumpShop(tester, {'item_count': 2, 'total': 9.3, 'items': []});

    expect(tester.takeException(), isNull);
    expect(find.text('\$9.30'), findsOneWidget);
  });
}
