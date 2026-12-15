import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:mvvm_sip_demo/core/theme.dart';
import 'package:mvvm_sip_demo/models/shopping/product.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/viewmodels/shopping_viewmodel.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/views/widgets/quantity_selector.dart';

class ProductGridItem extends StatelessWidget {
  final Product product;

  const ProductGridItem({
    super.key,
    required this.product,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.colors.card,
        borderRadius: BorderRadius.circular(16),
        border: context.isDark ? Border.all(color: context.colors.border) : null,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Image Area
          Expanded(
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: context.colors.inset,
                borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
              ),
              child: CachedNetworkImage(
                imageUrl: product.imageUrl,
                fit: BoxFit.contain,
                placeholder: (context, url) => Center(
                   child: Icon(Icons.image, color: context.colors.textMuted),
                ),
                errorWidget: (context, url, error) => Center(
                   child: Icon(Icons.image_not_supported, color: context.colors.textMuted),
                ),
              ),
            ),
          ),
          
          // Details Area
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  product.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: context.colors.text,
                  ),
                ),
                // Unit of measure, only when the shop set one.
                if (product.unitLabel != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    product.unitLabel!,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: context.colors.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                     Text(
                      '\$${product.price.toStringAsFixed(2)}',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                            color: context.colors.text,
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                          ),
                    ),
                    Consumer<ShoppingViewModel>(
                      builder: (context, viewModel, child) {
                        final quantity = viewModel.getProductQuantity(product.productId);
                        return QuantitySelector(
                          quantity: quantity,
                          onAdd: () => viewModel.addToCart(viewModel.userId, product.productId),
                          onIncrement: () => viewModel.updateCartQuantity(viewModel.userId, product.productId, quantity + 1),
                          onRemove: () => viewModel.updateCartQuantity(viewModel.userId, product.productId, quantity - 1),
                          maxQuantity: product.stock,
                        );
                      },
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
}
