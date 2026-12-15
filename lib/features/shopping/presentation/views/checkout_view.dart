import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:mvvm_sip_demo/core/theme.dart';
import 'package:mvvm_sip_demo/core/routes.dart';
import 'package:mvvm_sip_demo/models/shopping/product.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/viewmodels/shopping_viewmodel.dart';
import 'package:mvvm_sip_demo/shared/widgets/payment_method_sheet.dart';
import 'package:mvvm_sip_demo/core/di/inject.dart';
import 'package:mvvm_sip_demo/core/services/otp_auth_service.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/viewmodels/shop_payment_viewmodel.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/views/payment_status_view.dart';
import 'package:mvvm_sip_demo/services/payment_service.dart';

class CheckoutView extends StatefulWidget {
  const CheckoutView({super.key});

  @override
  State<CheckoutView> createState() => _CheckoutViewState();
}

class _CheckoutViewState extends State<CheckoutView> {
  bool _isPromoExpanded = false;
  bool _paying = false;
  final TextEditingController _promoController = TextEditingController();

  @override
  void dispose() {
    _promoController.dispose();
    super.dispose();
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  /// Opens the status screen for [payments] and, once it closes, refreshes the
  /// cart and orders from the backend (which removed the paid items itself).
  Future<void> _followPayment(ShopPaymentViewModel payments, ShoppingViewModel shop) async {
    final result = await Navigator.of(context).push<ShopPayment?>(
      MaterialPageRoute(
        builder: (_) => ChangeNotifierProvider.value(
          value: payments,
          child: const PaymentStatusView(),
        ),
      ),
    );
    payments.dispose();
    if (!mounted) return;
    if (result != null && result.isPaid) {
      shop.removeDiscount();
      await shop.loadCart(shop.userId);
      await shop.loadOrders(userId: shop.userId);
      if (!mounted) return;
      Navigator.of(context).pushNamedAndRemoveUntil(Routes.orderHistory, (route) => route.isFirst);
    }
  }

  Future<void> _pay(ShoppingViewModel shop) async {
    setState(() => _paying = true);
    try {
      final payments = getIt<ShopPaymentViewModel>();
      // A payment from an earlier session that is still open: show it rather
      // than starting a second one.
      if (await payments.resumeSaved()) {
        if (!mounted) return;
        await _followPayment(payments, shop);
        return;
      }
      if (payments.payment?.isPaid ?? false) {
        // It went through while the app was closed.
        payments.dispose();
        _snack('Your earlier payment went through. Your order is confirmed.');
        await shop.loadCart(shop.userId);
        await shop.loadOrders(userId: shop.userId);
        return;
      }

      final creds = await getIt<OtpAuthService>().getStoredCredentials();
      if (!mounted) return;
      final choice = await PaymentMethodSheet.show(
        context,
        amount: shop.total,
        initialPhone: creds?['username'],
      );
      if (choice == null || !mounted) {
        payments.dispose();
        return;
      }

      final started = await payments.start(
        method: choice.method,
        phone: choice.phone,
        discountCode: shop.discountCode,
      );
      if (!mounted) return;
      if (!started) {
        _snack(payments.error ?? "We couldn't start the payment. No charge was made.");
        payments.dispose();
        return;
      }
      await _followPayment(payments, shop);
    } finally {
      if (mounted) setState(() => _paying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Checkout'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios, size: 20),
          onPressed: () { Future.delayed(Duration.zero, () { if (context.mounted) Navigator.pop(context); }); },
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.more_horiz),
            onPressed: () {},
          ),
        ],
      ),
      body: Consumer<ShoppingViewModel>(
        builder: (context, viewModel, child) {
          final List<dynamic> cartItems = viewModel.cart['items'] ?? [];
          final double subtotal =
              (viewModel.cart['total'] as num?)?.toDouble() ?? 0.0;
          // const double shipping = 0.0; // Mock shipping
          // final double total = subtotal + shipping;
          // Use total from VM to include discount
          final double total = viewModel.total;
          final double discount = viewModel.discountAmount;

          return SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Items List
                ...cartItems.map((item) {
                  final productData = item['product'];
                  final product = Product.fromJson(productData);
                  final quantity = item['quantity'] as int;

                  return _buildCheckoutItem(
                    name: product.name,
                    price: product.price,
                    quantity: quantity,
                    imageUrl: product.imageUrl,
                    category: product.category,
                    stockLabel: product.stockLabelFor(quantity),
                    stockShort: product.isOutOfStock || quantity > product.stock,
                    onDelete: () => _confirmDelete(() =>
                        viewModel.removeFromCart(viewModel.userId, product.productId)),
                    onIncrement: () {
                      // No more than is in stock (the server caps it too).
                      if (quantity < product.stock) {
                        viewModel.addToCart(viewModel.userId, product.productId);
                      }
                    },
                    onDecrement: () {
                      if (quantity > 1) {
                        viewModel.addToCart(viewModel.userId, product.productId,
                            quantity: -1);
                      } else {
                        viewModel.removeFromCart(viewModel.userId, product.productId);
                      }
                    },
                  );
                }),

                const SizedBox(height: 24),

                const Text(
                  'Payment Details',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 16),

                // Promo Code
                if (viewModel.discountCode != null)
                  Container(
                    margin: const EdgeInsets.only(bottom: 24),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 12),
                    decoration: BoxDecoration(
                      color: context.colors.success.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: context.colors.success.withValues(alpha: 0.4)),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.check_circle,
                            color: context.colors.success, size: 20),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            '${viewModel.discountCode} Applied',
                            style: TextStyle(
                              color: context.colors.success,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        GestureDetector(
                          onTap: () => viewModel.removeDiscount(),
                          child: Icon(Icons.close,
                              size: 20, color: context.colors.success),
                        ),
                      ],
                    ),
                  )
                else
                  Column(
                    children: [
                      InkWell(
                        onTap: () {
                          setState(() {
                            _isPromoExpanded = !_isPromoExpanded;
                          });
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 12),
                          decoration: BoxDecoration(
                            color: context.colors.card,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: context.colors.border),
                          ),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: context.colors.cta.withValues(alpha: 0.14),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(Icons.percent,
                                    color: context.colors.accent, size: 20),
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      'Have a promo code?',
                                      style: TextStyle(
                                          fontWeight: FontWeight.w600),
                                    ),
                                    if (!_isPromoExpanded)
                                      Text(
                                        'Use your promo code or voucher',
                                        style: TextStyle(
                                            color: context.colors.textMuted,
                                            fontSize: 12),
                                      ),
                                  ],
                                ),
                              ),
                              Text(
                                _isPromoExpanded ? "Close" : "Add",
                                style: const TextStyle(
                                    color: Colors.blue,
                                    fontWeight: FontWeight.bold),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (_isPromoExpanded)
                        Padding(
                          padding: const EdgeInsets.only(top: 12.0),
                          child: Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _promoController,
                                  decoration: InputDecoration(
                                    hintText: "Enter voucher",
                                    filled: true,
                                    fillColor: context.colors.inset,
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(8),
                                      borderSide: BorderSide.none,
                                    ),
                                    contentPadding: const EdgeInsets.symmetric(
                                        horizontal: 16, vertical: 12),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              ElevatedButton(
                                onPressed: () {
                                  if (_promoController.text.isNotEmpty) {
                                    viewModel
                                        .applyDiscount(_promoController.text);
                                    setState(() {
                                      _isPromoExpanded = false;
                                      _promoController.clear();
                                    });
                                  }
                                },
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: context.colors.accentFill,
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(8)),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 24, vertical: 14),
                                ),
                                child: viewModel.isCheckingVoucher
                                    ? const SizedBox(
                                        width: 20,
                                        height: 20,
                                        child: CircularProgressIndicator(
                                            color: Colors.white,
                                            strokeWidth: 2))
                                    : const Text("Apply",
                                        style: TextStyle(color: Colors.white)),
                              )
                            ],
                          ),
                        ),
                      const SizedBox(height: 24),
                    ],
                  ),

                // Summary
                _buildSummaryRow('Subtotal', subtotal),
                // _buildSummaryRow('Shipping', shipping),
                if (discount > 0)
                  _buildSummaryRow(
                      'Discount (${viewModel.discountCode})', -discount,
                      color: context.colors.success),
                const Divider(height: 32),
                _buildSummaryRow('Total', total, isTotal: true),

                const SizedBox(height: 32),

                // Checkout Button
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: _paying ? null : () => _pay(viewModel),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: context.colors.accentFill, // Orange
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(24),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 16),
                    ),
                    child: Text(
                      _paying ? 'Starting payment...' : 'Proceed to Pay',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildCheckoutItem({
    required String name,
    required double price,
    required int quantity,
    required String imageUrl,
    required String category,
    required String stockLabel,
    required bool stockShort,
    required VoidCallback onDelete,
    required VoidCallback onIncrement,
    required VoidCallback onDecrement,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.colors.card,
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Image.network(
              imageUrl,
              width: 80,
              height: 80,
              fit: BoxFit.cover,
              errorBuilder: (c, o, s) =>
                  Container(color: context.colors.inset, width: 80, height: 80),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 16),
                      ),
                    ),
                    Icon(Icons.more_horiz, color: context.colors.textMuted),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Text(category.isNotEmpty ? category : 'General',
                        style:
                            TextStyle(color: context.colors.textSecondary, fontSize: 12)),
                    const SizedBox(width: 4),
                    Icon(Icons.circle, size: 4, color: context.colors.textMuted),
                    const SizedBox(width: 4),
                    Text(stockLabel,
                        style: TextStyle(
                            fontSize: 12,
                            color: stockShort ? context.colors.error : null)),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        color: context.colors.inset,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: [
                          GestureDetector(
                            onTap: onDecrement,
                            child: _buildQtyBtn(Icons.remove),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: Text('$quantity',
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold)),
                          ),
                          GestureDetector(
                            onTap: onIncrement,
                            child: _buildQtyBtn(Icons.add),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 16),
                    Text(
                      '\$${price.toStringAsFixed(2)}',
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, fontSize: 18),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'USD',
                      style: TextStyle(
                          color: context.colors.accent,
                          fontWeight: FontWeight.bold,
                          fontSize: 10),
                    ),
                    const Spacer(),
                    GestureDetector(
                      onTap: onDelete,
                      child:
                          Icon(Icons.delete_outline, color: context.colors.error),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQtyBtn(IconData icon) {
    return Container(
      width: 32,
      height: 32,
      alignment: Alignment.center,
      child: Icon(icon, size: 16),
    );
  }

  Widget _buildSummaryRow(String label, double amount,
      {bool isTotal = false, Color? color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(
              fontWeight: isTotal ? FontWeight.bold : FontWeight.w500,
              fontSize: isTotal ? 18 : 14,
              color: color ?? (isTotal ? context.colors.text : context.colors.textSecondary),
            ),
          ),
          Text(
            '\$${amount.toStringAsFixed(2)}',
            style: TextStyle(
              fontWeight: isTotal ? FontWeight.bold : FontWeight.bold,
              fontSize: isTotal ? 18 : 14,
              color: color ?? context.colors.text,
            ),
          ),
        ],
      ),
    );
  }

  void _confirmDelete(VoidCallback onConfirm) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove Item'),
        content: const Text(
            'Are you sure you want to remove this item from your cart?'),
        actions: [
          TextButton(
            onPressed: () { Future.delayed(Duration.zero, () { if (context.mounted) Navigator.pop(context); }); },
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              onConfirm();
            },
            child: Text('Remove', style: TextStyle(color: context.colors.error)),
          ),
        ],
      ),
    );
  }
}
