import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:mvvm_sip_demo/core/theme.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/viewmodels/shop_payment_viewmodel.dart';
import 'package:mvvm_sip_demo/services/payment_service.dart';

/// Opens Paynow's payment page in an in-app browser tab (Custom Tabs on
/// Android, Safari view on iOS), so card details are typed into Paynow's own
/// page, never into this app.
Future<bool> openPaynowPage(Uri url) =>
    launchUrl(url, mode: LaunchMode.inAppBrowserView);

/// Follows one payment until the backend reports a final status. Pops with
/// the last [ShopPayment] it saw (null if none).
class PaymentStatusView extends StatefulWidget {
  const PaymentStatusView({super.key, this.openPage = openPaynowPage});

  /// Opens the Paynow page for card payments. Replaced in tests.
  final Future<bool> Function(Uri url) openPage;

  @override
  State<PaymentStatusView> createState() => _PaymentStatusViewState();
}

class _PaymentStatusViewState extends State<PaymentStatusView>
    with WidgetsBindingObserver {
  String? _openedPageFor;
  bool _pageFailed = false;
  bool _closedTab = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeOpenPage());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Coming back from the Paynow page (or from the phone's prompt): check now
  // instead of waiting for the next poll.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      context.read<ShopPaymentViewModel>().checkNow();
    }
  }

  Future<void> _maybeOpenPage({bool force = false}) async {
    final p = context.read<ShopPaymentViewModel>().payment;
    final url = p?.redirectUrl;
    if (p == null || !p.isCard || !p.isOpen || url == null) return;
    if (!force && _openedPageFor == p.reference) return;
    _openedPageFor = p.reference;
    bool ok;
    try {
      ok = await widget.openPage(Uri.parse(url));
    } catch (_) {
      ok = false;
    }
    if (mounted) setState(() => _pageFailed = !ok);
  }

  void _close(ShopPaymentViewModel vm) {
    vm.stopWatching();
    Navigator.of(context).pop(vm.payment);
  }

  @override
  Widget build(BuildContext context) {
    final vm = context.watch<ShopPaymentViewModel>();
    final p = vm.payment;
    if (p != null && p.isPaid && p.isCard && !_closedTab) {
      _closedTab = true;
      // Best effort: closes the Paynow tab where the platform allows it.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        closeInAppWebView().catchError((_) {});
      });
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close(vm);
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Payment'),
          leading: IconButton(
            tooltip: 'Close',
            icon: const Icon(Icons.close),
            onPressed: () => _close(vm),
          ),
        ),
        body: SafeArea(
          child: p == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
                  children: [
                    Center(
                      child: ConstrainedBox(
                        // Keeps lines readable on tablets and wide windows.
                        constraints: const BoxConstraints(maxWidth: 480),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (vm.isOffline) const _OfflineNotice(),
                            _StatusHeader(payment: p),
                            const SizedBox(height: 24),
                            _Summary(payment: p),
                            const SizedBox(height: 24),
                            ..._actions(context, vm, p),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  List<Widget> _actions(BuildContext context, ShopPaymentViewModel vm, ShopPayment p) {
    if (p.isOpen) {
      return [
        if (p.isCard)
          _PrimaryButton(
            key: const Key('open-paynow'),
            label: _pageFailed ? 'Open the Paynow page' : 'Open the Paynow page again',
            onPressed: () => _maybeOpenPage(force: true),
          ),
        if (p.isCard) const SizedBox(height: 12),
        OutlinedButton(
          key: const Key('check-again'),
          onPressed: vm.isChecking ? null : vm.checkNow,
          style: _outlined(context),
          child: Text(vm.isChecking ? 'Checking...' : 'Check again'),
        ),
        const SizedBox(height: 16),
        Text(
          'You can close this screen. The payment keeps going, and we will '
          'pick it up again the next time you open checkout.',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: context.colors.textSecondary),
        ),
      ];
    }
    if (p.isPaid) {
      return [
        _PrimaryButton(
          key: const Key('payment-done'),
          label: 'Done',
          onPressed: () => Navigator.of(context).pop(p),
        ),
      ];
    }
    return [
      _PrimaryButton(
        key: const Key('payment-retry'),
        label: 'Try again',
        onPressed: () => Navigator.of(context).pop(p),
      ),
    ];
  }
}

ButtonStyle _outlined(BuildContext context) => OutlinedButton.styleFrom(
  foregroundColor: context.colors.accent,
  side: BorderSide(color: context.colors.accent),
  minimumSize: const Size.fromHeight(52),
  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
  textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
);

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({super.key, required this.label, required this.onPressed});
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => FilledButton(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: context.colors.accentFill,
          minimumSize: const Size.fromHeight(52),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        child: Text(label),
      );
}

class _StatusHeader extends StatelessWidget {
  const _StatusHeader({required this.payment});
  final ShopPayment payment;

  ({IconData icon, Color color, String title}) _lookFor(BuildContext context) {
    switch (payment.status) {
      case 'paid':
        return (icon: Icons.check_circle_outline, color: WunzaColors.success, title: 'Order confirmed');
      case 'cancelled':
        return (icon: Icons.cancel_outlined, color: context.colors.textSecondary, title: 'Payment cancelled');
      case 'expired':
        return (icon: Icons.timer_off_outlined, color: context.colors.textSecondary, title: 'Payment timed out');
      case 'failed':
        return (icon: Icons.error_outline, color: WunzaColors.error, title: 'Payment not completed');
      default:
        return payment.isCard
            ? (icon: Icons.credit_card, color: context.colors.accent, title: 'Waiting for Paynow')
            : (icon: Icons.phone_android, color: context.colors.accent, title: 'Waiting for your approval');
    }
  }

  @override
  Widget build(BuildContext context) {
    final look = _lookFor(context);
    final theme = Theme.of(context);
    return Semantics(
      liveRegion: true,
      child: Column(
        children: [
          Icon(look.icon, size: 56, color: look.color),
          const SizedBox(height: 16),
          Text(look.title,
              key: const Key('payment-title'),
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Text(payment.message,
              key: const Key('payment-message'),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyLarge),
          if (payment.isOpen && payment.instructions != null) ...[
            const SizedBox(height: 8),
            Text(payment.instructions!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: context.colors.textSecondary)),
          ],
          if (payment.isOpen) ...[
            const SizedBox(height: 20),
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2.5, color: context.colors.accent),
            ),
          ],
        ],
      ),
    );
  }
}

class _Summary extends StatelessWidget {
  const _Summary({required this.payment});
  final ShopPayment payment;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(color: context.colors.textSecondary);
    Widget row(String label, String value, {TextStyle? style}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              Expanded(child: Text(label, style: muted)),
              Text(value, style: style ?? theme.textTheme.bodyLarge),
            ],
          ),
        );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: theme.dividerColor),
      ),
      child: Column(
        children: [
          row('Amount', '${payment.currency} ${payment.amount.toStringAsFixed(2)}',
              style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                  fontFeatures: const [FontFeature.tabularFigures()])),
          row('Method', _methodLabel(payment.method)),
          row('Reference', payment.reference,
              style: theme.textTheme.bodyMedium?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()])),
        ],
      ),
    );
  }

  static String _methodLabel(String method) => switch (method) {
        'ecocash' => 'EcoCash',
        'onemoney' => 'OneMoney',
        'card' => 'Card (Paynow)',
        _ => method,
      };
}

class _OfflineNotice extends StatelessWidget {
  const _OfflineNotice();

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: WunzaColors.orangeAccent),
        ),
        child: const Row(
          children: [
            Icon(Icons.wifi_off, color: WunzaColors.orangeAccent),
            SizedBox(width: 12),
            Expanded(
              child: Text(
                "Can't reach the server. We'll keep trying. Your payment is not lost.",
                style: TextStyle(fontSize: 14),
              ),
            ),
          ],
        ),
      );
}
