enum ProductViewMode { extraSmall, small, medium, large }

class Product {
  final String productId;
  final String name;
  final double price;
  final String description;
  final int stock;
  final String category;
  final String imageUrl;
  final DateTime createdAt;
  /// How the product is sold ("kg", "each", "pack"...). Null when the shop has not
  /// set one: the app then shows no unit instead of guessing.
  final String? unit;
  final double? discountPrice;
  final double averageRating;
  final int reviewCount;
  final bool isTrending;
  final String? storeName;
  final bool verifiedSeller;
  final bool deliveryAvailable;

  Product({
    required this.productId,
    required this.name,
    required this.price,
    this.description = '',
    this.stock = 0,
    this.category = '',
    this.imageUrl = '',
    this.unit,
    DateTime? createdAt,
    this.discountPrice,
    this.averageRating = 0,
    this.reviewCount = 0,
    this.isTrending = false,
    this.storeName,
    this.verifiedSeller = false,
    this.deliveryAvailable = false,
  }) : createdAt = createdAt ?? DateTime.now();

  Map<String, dynamic> toJson() {
    return {
      'product_id': productId,
      'name': name,
      'price': price,
      'description': description,
      'stock': stock,
      'category': category,
      'image_url': imageUrl,
      'unit': unit,
      'created_at': createdAt.toIso8601String(),
      'discountPrice': discountPrice,
      'averageRating': averageRating,
      'reviewCount': reviewCount,
      'isTrending': isTrending,
      'storeName': storeName,
      'verifiedSeller': verifiedSeller,
      'deliveryAvailable': deliveryAvailable,
    };
  }

  factory Product.fromJson(Map<String, dynamic> json) {
    return Product(
      productId: json['_id'] ?? json['product_id'] ?? '',
      name: json['name'] ?? '',
      price: (json['price'] ?? 0).toDouble(),
      description: json['description'] ?? '',
      // The real stock from the server. (Older builds turned 0 into 100, so sold-out
      // products looked available.)
      stock: (json['stock'] is num) ? (json['stock'] as num).toInt().clamp(0, 1 << 30) : 0,
      category: json['category'] ?? '',
      imageUrl: json['imageUrl'] ?? json['image_url'] ?? '',
      unit: (json['unit'] is String && (json['unit'] as String).trim().isNotEmpty)
          ? (json['unit'] as String).trim()
          : null,
      createdAt: json['created_at'] != null
          ? DateTime.parse(json['created_at'])
          : null,
      discountPrice: (json['discountPrice'] as num?)?.toDouble(),
      averageRating: (json['averageRating'] as num?)?.toDouble() ?? 0,
      reviewCount: (json['reviewCount'] as num?)?.toInt() ?? 0,
      isTrending: json['isTrending'] as bool? ?? false,
      storeName: json['storeName'] as String?,
      verifiedSeller: json['verifiedSeller'] as bool? ?? false,
      deliveryAvailable: json['deliveryAvailable'] as bool? ?? false,
    );
  }

  bool get isOutOfStock => stock <= 0;

  /// What to tell a shopper about stock, given how many they have in the cart.
  String stockLabelFor(int inCart) {
    if (stock <= 0) return 'Out of stock';
    if (inCart > stock || stock <= 5) return 'Only $stock left';
    return 'In stock';
  }

  /// "each", "per kg", "per pack"... or null when no unit is set.
  String? get unitLabel {
    final u = unit;
    if (u == null || u.isEmpty) return null;
    return u == 'each' ? 'each' : 'per $u';
  }
}
