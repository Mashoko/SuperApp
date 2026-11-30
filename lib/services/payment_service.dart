import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// How the customer pays. EcoCash and OneMoney send a prompt to the payer's
/// phone; card opens Paynow's own payment page.
enum ShopPaymentMethod { ecocash, onemoney, card }

extension ShopPaymentMethodX on ShopPaymentMethod {
  String get apiValue => name;
  String get label => switch (this) {
        ShopPaymentMethod.ecocash => 'EcoCash',
        ShopPaymentMethod.onemoney => 'OneMoney',
        ShopPaymentMethod.card => 'Card',
      };
  bool get needsPhone => this != ShopPaymentMethod.card;
}

/// A payment as the backend reports it. The backend is the only source of
/// truth: the app never decides on its own that a payment succeeded.
class ShopPayment {
  ShopPayment({
    required this.reference,
    required this.status,
    required this.method,
    required this.amount,
    required this.currency,
    required this.message,
    this.instructions,
    this.redirectUrl,
    this.orderId,
    this.expiresAt,
  });

  final String reference;

  /// created, sent, paid, failed, cancelled or expired.
  final String status;
  final String method;
  final double amount;
  final String currency;
  final String message;
  final String? instructions;
  final String? redirectUrl;
  final String? orderId;
  final DateTime? expiresAt;

  bool get isOpen => status == 'created' || status == 'sent';
  bool get isPaid => status == 'paid';
  bool get isCard => method == 'card';

  factory ShopPayment.fromJson(Map<String, dynamic> json) => ShopPayment(
        reference: json['reference'] as String,
        status: json['status'] as String,
        method: (json['method'] ?? '') as String,
        amount: (json['amount'] as num?)?.toDouble() ?? 0,
        currency: (json['currency'] ?? 'USD') as String,
        message: (json['message'] ?? '') as String,
        instructions: json['instructions'] as String?,
        redirectUrl: json['redirectUrl'] as String?,
        orderId: json['orderId'] as String?,
        expiresAt: json['expiresAt'] is String
            ? DateTime.tryParse(json['expiresAt'] as String)
            : null,
      );
}

/// Outcome of asking the backend to start a checkout.
class CheckoutStart {
  CheckoutStart.started(this.payment)
      : error = null,
        alreadyInProgress = false;
  CheckoutStart.inProgress(this.payment, this.error) : alreadyInProgress = true;
  CheckoutStart.failed(this.error, {this.payment}) : alreadyInProgress = false;

  final ShopPayment? payment;

  /// Customer-ready text when the payment did not start.
  final String? error;

  /// The backend already has an open payment for this user; [payment] is it.
  final bool alreadyInProgress;

  bool get ok => payment != null && error == null;
}

/// Result of [ShopPaymentService.fetch].
class PaymentFetch {
  const PaymentFetch.found(ShopPayment this.payment) : notFound = false;
  const PaymentFetch.notFound()
      : payment = null,
        notFound = true;
  const PaymentFetch.unreachable()
      : payment = null,
        notFound = false;

  final ShopPayment? payment;

  /// The backend has no such payment for this user.
  final bool notFound;
}

/// Talks to the backend's /api/payments routes. Holds no payment provider
/// credentials: those exist only on the server.
class ShopPaymentService {
  ShopPaymentService({http.Client? client}) : _client = client ?? http.Client();

  static const String _base = 'https://superapp-diht.onrender.com/api/payments';
  static const String offlineMessage =
      'No connection. Check your internet and try again.';
  static const Duration _timeout = Duration(seconds: 30);

  final http.Client _client;

  Future<CheckoutStart> startCheckout({
    required ShopPaymentMethod method,
    String? phone,
    String? shippingAddress,
    String? discountCode,
  }) async {
    final http.Response res;
    try {
      res = await _client
          .post(
            Uri.parse('$_base/shop/checkout'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({
              'method': method.apiValue,
              if (method.needsPhone) 'phone': phone,
              if (shippingAddress != null) 'shippingAddress': shippingAddress,
              if (discountCode != null && discountCode.isNotEmpty)
                'discountCode': discountCode,
            }),
          )
          .timeout(_timeout);
    } catch (_) {
      return CheckoutStart.failed(offlineMessage);
    }

    final body = _decode(res.body);
    final payment = body['payment'] is Map<String, dynamic>
        ? ShopPayment.fromJson(body['payment'] as Map<String, dynamic>)
        : null;
    final message = body['message'] is String ? body['message'] as String : null;

    if (res.statusCode == 201 && payment != null) {
      return CheckoutStart.started(payment);
    }
    if (res.statusCode == 409 && payment != null) {
      return CheckoutStart.inProgress(
          payment, message ?? 'You already have a payment in progress.');
    }
    if (res.statusCode == 429) {
      return CheckoutStart.failed(
          'Too many payment attempts. Please wait a few minutes and try again.');
    }
    return CheckoutStart.failed(
      message ?? "We couldn't start the payment. No charge was made. Please try again.",
      payment: payment,
    );
  }

  /// Latest status from the backend, which checks with Paynow. When the
  /// backend cannot be reached, [PaymentFetch.payment] is null and
  /// [PaymentFetch.notFound] false, so callers keep waiting rather than
  /// assuming anything about the payment.
  Future<PaymentFetch> fetch(String reference) async {
    try {
      final res = await _client
          .get(Uri.parse('$_base/${Uri.encodeComponent(reference)}'))
          .timeout(_timeout);
      if (res.statusCode == 404) return const PaymentFetch.notFound();
      if (res.statusCode != 200) return const PaymentFetch.unreachable();
      final p = _decode(res.body)['payment'];
      return p is Map<String, dynamic>
          ? PaymentFetch.found(ShopPayment.fromJson(p))
          : const PaymentFetch.unreachable();
    } catch (_) {
      return const PaymentFetch.unreachable();
    }
  }

  Future<List<ShopPayment>> history() async {
    try {
      final res = await _client.get(Uri.parse(_base)).timeout(_timeout);
      if (res.statusCode != 200) return const [];
      final list = _decode(res.body)['payments'];
      if (list is! List) return const [];
      return list
          .whereType<Map<String, dynamic>>()
          .map(ShopPayment.fromJson)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Map<String, dynamic> _decode(String body) {
    try {
      final d = jsonDecode(body);
      return d is Map<String, dynamic> ? d : const {};
    } catch (_) {
      return const {};
    }
  }
}

/// Remembers the reference of a payment that has not finished, so a restart
/// or a dropped connection resumes it instead of letting the customer pay
/// twice.
class PendingPaymentStore {
  static const String _key = 'shop_payment_pending_reference';

  Future<String?> load() async =>
      (await SharedPreferences.getInstance()).getString(_key);

  Future<void> save(String reference) async =>
      (await SharedPreferences.getInstance()).setString(_key, reference);

  Future<void> clear() async =>
      (await SharedPreferences.getInstance()).remove(_key);
}
