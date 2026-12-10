import 'package:flutter/material.dart';
import 'package:mvvm_sip_demo/core/theme.dart';

class QuantitySelector extends StatelessWidget {
  final int quantity;
  final VoidCallback onAdd;
  final VoidCallback onRemove;
  final VoidCallback onIncrement;

  /// How many can be bought (the stock). Null means no limit is known.
  final int? maxQuantity;

  const QuantitySelector({
    super.key,
    required this.quantity,
    required this.onAdd,
    required this.onRemove,
    required this.onIncrement,
    this.maxQuantity,
  });

  @override
  Widget build(BuildContext context) {
    final max = maxQuantity;
    if (quantity == 0 && max != null && max <= 0) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: WunzaColors.premiumGrey,
          borderRadius: BorderRadius.circular(20),
        ),
        child: const Text(
          'Out of stock',
          style: TextStyle(
            color: WunzaColors.textSecondary,
            fontWeight: FontWeight.bold,
            fontSize: 12,
          ),
        ),
      );
    }
    if (quantity == 0) {
      return GestureDetector(
        onTap: onAdd,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: WunzaColors.premiumText,
            borderRadius: BorderRadius.circular(20),
          ),
          child: const Text(
            "Add",
            style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
              fontSize: 12,
            ),
          ),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: WunzaColors.premiumGrey,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            onPressed: onRemove,
            icon: const Icon(Icons.remove, size: 16),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            color: WunzaColors.premiumText,
          ),
          Text(
            '$quantity',
            style: const TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: 14,
            ),
          ),
          IconButton(
            // No more than is in stock.
            onPressed: (max != null && quantity >= max) ? null : onIncrement,
            icon: const Icon(Icons.add, size: 16),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            color: WunzaColors.premiumText,
            disabledColor: WunzaColors.textSecondary,
          ),
        ],
      ),
    );
  }
}
