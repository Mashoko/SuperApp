import 'package:flutter/material.dart';
import 'package:mvvm_sip_demo/core/theme.dart';
import 'package:mvvm_sip_demo/services/payment_service.dart';

/// What the customer picked in [PaymentMethodSheet].
class PaymentChoice {
  const PaymentChoice(this.method, {this.phone});
  final ShopPaymentMethod method;

  /// Local form 07XXXXXXXX; only for EcoCash and OneMoney.
  final String? phone;
}

/// Turns what the customer typed into the local form 07XXXXXXXX, or null.
/// Same rule as the backend (structure only, no carrier table).
String? normalizeZimMobile(String input) {
  final digits = input.replaceAll(RegExp(r'[\s\-()]'), '');
  if (!RegExp(r'^\+?\d+$').hasMatch(digits)) return null;
  var local = digits;
  if (local.startsWith('+263')) {
    local = '0${local.substring(4)}';
  } else if (local.startsWith('263')) {
    local = '0${local.substring(3)}';
  }
  return RegExp(r'^07\d{8}$').hasMatch(local) ? local : null;
}

/// Bottom sheet that asks how to pay (EcoCash, OneMoney or card through
/// Paynow) and, for mobile money, which number gets the prompt. It only
/// collects the choice: the backend starts and confirms the payment.
class PaymentMethodSheet {
  /// Resolves to the choice, or null if the customer closed the sheet.
  /// [initialPhone] pre-fills the number (any form; it is normalised).
  static Future<PaymentChoice?> show(
    BuildContext context, {
    required double amount,
    String? initialPhone,
  }) {
    return showModalBottomSheet<PaymentChoice>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => _PaymentMethodContent(
        amount: amount,
        initialPhone:
            initialPhone == null ? null : normalizeZimMobile(initialPhone),
      ),
    );
  }
}

class _PaymentMethodContent extends StatefulWidget {
  const _PaymentMethodContent({required this.amount, this.initialPhone});
  final double amount;
  final String? initialPhone;

  @override
  State<_PaymentMethodContent> createState() => _PaymentMethodContentState();
}

class _PaymentMethodContentState extends State<_PaymentMethodContent> {
  ShopPaymentMethod _method = ShopPaymentMethod.ecocash;
  late final TextEditingController _phone =
      TextEditingController(text: widget.initialPhone ?? '');
  String? _phoneError;

  @override
  void dispose() {
    _phone.dispose();
    super.dispose();
  }

  void _submit() {
    if (_method.needsPhone) {
      final local = normalizeZimMobile(_phone.text);
      if (local == null) {
        setState(() => _phoneError =
            'Enter a valid Zimbabwean mobile number, for example 077 123 4567.');
        return;
      }
      Navigator.of(context).pop(PaymentChoice(_method, phone: local));
    } else {
      Navigator.of(context).pop(PaymentChoice(_method));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 8,
        bottom: MediaQuery.of(context).viewInsets.bottom +
            MediaQuery.of(context).padding.bottom +
            20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('Pay with Paynow',
                      style: theme.textTheme.titleLarge
                          ?.copyWith(fontWeight: FontWeight.bold)),
                ),
                IconButton(
                  tooltip: 'Close',
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const SizedBox(height: 4),
            _MethodTile(
              key: const Key('method-ecocash'),
              icon: Icons.phone_android,
              title: 'EcoCash',
              subtitle: 'Approve on your phone with your PIN',
              selected: _method == ShopPaymentMethod.ecocash,
              onTap: () => setState(() => _method = ShopPaymentMethod.ecocash),
            ),
            _MethodTile(
              key: const Key('method-onemoney'),
              icon: Icons.phone_android,
              title: 'OneMoney',
              subtitle: 'Approve on your phone with your PIN',
              selected: _method == ShopPaymentMethod.onemoney,
              onTap: () => setState(() => _method = ShopPaymentMethod.onemoney),
            ),
            _MethodTile(
              key: const Key('method-card'),
              icon: Icons.credit_card,
              title: 'Card',
              subtitle: 'Visa, Mastercard or ZimSwitch on the Paynow page',
              selected: _method == ShopPaymentMethod.card,
              onTap: () => setState(() => _method = ShopPaymentMethod.card),
            ),
            if (_method.needsPhone) ...[
              const SizedBox(height: 16),
              TextField(
                key: const Key('payment-phone'),
                controller: _phone,
                keyboardType: TextInputType.phone,
                autofillHints: const [AutofillHints.telephoneNumber],
                style: const TextStyle(fontSize: 16),
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submit(),
                onChanged: (_) {
                  if (_phoneError != null) setState(() => _phoneError = null);
                },
                decoration: InputDecoration(
                  labelText: '${_method.label} number',
                  hintText: '077 123 4567',
                  errorText: _phoneError,
                  errorMaxLines: 2,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ],
            const SizedBox(height: 20),
            SizedBox(
              height: 52,
              child: FilledButton(
                key: const Key('payment-submit'),
                onPressed: _submit,
                style: FilledButton.styleFrom(
                  backgroundColor: context.lightOr(WunzaColors.primary, AppColors.dark.accentFill),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
                child: Text(
                  'Pay \$${widget.amount.toStringAsFixed(2)}',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MethodTile extends StatelessWidget {
  const _MethodTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Semantics(
            selected: selected,
            button: true,
            child: Container(
              constraints: const BoxConstraints(minHeight: 56),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: selected ? context.lightOr(WunzaColors.primary, AppColors.dark.accent) : Theme.of(context).dividerColor,
                  width: selected ? 2 : 1,
                ),
              ),
              child: Row(
                children: [
                  Icon(icon, color: selected ? context.lightOr(WunzaColors.primary, AppColors.dark.accent) : null),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title,
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                        Text(subtitle,
                            style: TextStyle(
                                fontSize: 14,
                                color: Theme.of(context).textTheme.bodySmall?.color)),
                      ],
                    ),
                  ),
                  Icon(
                    selected ? Icons.radio_button_checked : Icons.radio_button_off,
                    color: selected ? context.lightOr(WunzaColors.primary, AppColors.dark.accent) : null,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
