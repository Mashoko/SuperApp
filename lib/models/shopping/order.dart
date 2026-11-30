import 'package:mvvm_sip_demo/models/shopping/cart_item.dart';
import 'package:mvvm_sip_demo/models/shopping/order_status.dart';

class Order {
  final String orderId;
  final String userId;
  final List<CartItem> items;
  final String shippingAddress;
  final OrderStatus status;
  final DateTime createdAt;
  final double totalAmount;
  final String? transactionId; // Provider reference for reconciliation
  final String paymentStatus; // e.g. 'pending', 'paid', 'failed'

  Order({
    required this.orderId,
    required this.userId,
    required this.items,
    required this.shippingAddress,
    this.status = OrderStatus.pending,
    DateTime? createdAt,
    this.transactionId,
    this.paymentStatus = 'pending',
    double? totalAmount,
  })  : createdAt = createdAt ?? DateTime.now(),
        // The server's total is what was charged (after any voucher).
        totalAmount =
            totalAmount ?? items.fold(0.0, (sum, item) => sum + item.total);

  bool get isPaid => paymentStatus == 'paid';

  Map<String, dynamic> toJson() {
    return {
      'order_id': orderId,
      'user_id': userId,
      'items': items.map((item) => item.toJson()).toList(),
      'shipping_address': shippingAddress,
      'status': status.value,
      'transaction_id': transactionId,
      'payment_status': paymentStatus,
      'total_amount': totalAmount,
      'created_at': createdAt.toIso8601String(),
    };
  }

  factory Order.fromJson(Map<String, dynamic> json) {
    return Order(
      orderId: json['order_id'] ?? '',
      userId: json['user_id'] ?? '',
      items: (json['items'] as List<dynamic>?)
              ?.map((item) => CartItem.fromJson(item))
              .toList() ??
          [],
      shippingAddress: json['shipping_address'] ?? '',
      status: OrderStatusExtension.fromString(json['status'] ?? 'pending'),
      createdAt: json['created_at'] != null
          ? DateTime.parse(json['created_at'])
          : null,
      transactionId: json['transaction_id']?.toString(),
      paymentStatus: (json['payment_status'] ?? 'pending').toString(),
      totalAmount: (json['total_amount'] as num?)?.toDouble(),
    );
  }
}

