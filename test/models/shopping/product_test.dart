import 'package:flutter_test/flutter_test.dart';
import 'package:mvvm_sip_demo/models/shopping/product.dart';

void main() {
  group('Product.fromJson', () {
    test('parses the new fields when present', () {
      final product = Product.fromJson({
        '_id': 'p1',
        'name': 'Wireless earbuds',
        'price': 49.99,
        'discountPrice': 39.99,
        'averageRating': 4.6,
        'reviewCount': 128,
        'isTrending': true,
        'storeName': 'Acme Electronics',
        'verifiedSeller': true,
        'deliveryAvailable': true,
      });

      expect(product.discountPrice, 39.99);
      expect(product.averageRating, 4.6);
      expect(product.reviewCount, 128);
      expect(product.isTrending, true);
      expect(product.storeName, 'Acme Electronics');
      expect(product.verifiedSeller, true);
      expect(product.deliveryAvailable, true);
    });

    test('defaults the new fields safely when absent (pre-migration data)', () {
      final product = Product.fromJson({
        '_id': 'p1',
        'name': 'Legacy product',
        'price': 10.0,
      });

      expect(product.discountPrice, isNull);
      expect(product.averageRating, 0);
      expect(product.reviewCount, 0);
      expect(product.isTrending, false);
      expect(product.storeName, isNull);
      expect(product.verifiedSeller, false);
      expect(product.deliveryAvailable, false);
    });
  });

  group('Product unit', () {
    Map<String, dynamic> json(Object? unit) =>
        {'_id': 'p1', 'name': 'Kettle', 'price': 20, if (unit != null) 'unit': unit};

    test('no unit from the server means no unit, not kg', () {
      final p = Product.fromJson(json(null));
      expect(p.unit, isNull);
      expect(p.unitLabel, isNull);
    });

    test('blank unit is treated as none', () {
      expect(Product.fromJson(json('  ')).unitLabel, isNull);
    });

    test('kg reads "per kg", each reads "each"', () {
      expect(Product.fromJson(json('kg')).unitLabel, 'per kg');
      expect(Product.fromJson(json('pack')).unitLabel, 'per pack');
      expect(Product.fromJson(json('each')).unitLabel, 'each');
    });
  });

  group('Product stock', () {
    Product withStock(Object? stock) =>
        Product.fromJson({'_id': 'p1', 'name': 'Phone', 'price': 50, if (stock != null) 'stock': stock});

    test('zero stock stays zero (it used to show as 100)', () {
      final p = withStock(0);
      expect(p.stock, 0);
      expect(p.isOutOfStock, isTrue);
      expect(p.stockLabelFor(0), 'Out of stock');
    });

    test('missing stock is treated as none, not as plenty', () {
      expect(withStock(null).isOutOfStock, isTrue);
    });

    test('low stock and more in the cart than in stock say how many are left', () {
      expect(withStock(3).stockLabelFor(1), 'Only 3 left');
      expect(withStock(20).stockLabelFor(25), 'Only 20 left');
      expect(withStock(20).stockLabelFor(2), 'In stock');
    });
  });
}
