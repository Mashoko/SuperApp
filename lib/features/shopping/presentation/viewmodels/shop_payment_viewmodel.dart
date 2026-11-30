import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mvvm_sip_demo/services/payment_service.dart';

/// Drives one shop payment from start to a final status reported by the
/// backend. It polls while the payment is open and remembers the reference
/// so the app can resume it after a restart or a lost connection.
class ShopPaymentViewModel extends ChangeNotifier {
  ShopPaymentViewModel(
    this._service,
    this._store, {
    this.pollInterval = const Duration(seconds: 4),
  });

  final ShopPaymentService _service;
  final PendingPaymentStore _store;
  final Duration pollInterval;

  ShopPayment? _payment;
  String? _error;
  bool _starting = false;
  bool _checking = false;
  bool _offline = false;
  Timer? _timer;
  bool _disposed = false;

  ShopPayment? get payment => _payment;

  /// Customer-ready text when a payment could not be started.
  String? get error => _error;
  bool get isStarting => _starting;
  bool get isChecking => _checking;

  /// The last status check could not reach the backend.
  bool get isOffline => _offline;

  /// Starts a checkout. Resolves true once there is a payment to follow
  /// (a new one, or the one already in progress).
  Future<bool> start({
    required ShopPaymentMethod method,
    String? phone,
    String? shippingAddress,
    String? discountCode,
  }) async {
    if (_starting) return false;
    _starting = true;
    _error = null;
    _notify();
    try {
      final out = await _service.startCheckout(
        method: method,
        phone: phone,
        shippingAddress: shippingAddress,
        discountCode: discountCode,
      );
      final p = out.payment;
      if (p != null && (out.ok || out.alreadyInProgress)) {
        await _follow(p);
        return true;
      }
      _error = out.error;
      return false;
    } finally {
      _starting = false;
      _notify();
    }
  }

  /// Picks up the payment saved by an earlier session, if any. Resolves true
  /// when there is one still open.
  Future<bool> resumeSaved() async {
    final reference = await _store.load();
    if (reference == null) return false;
    final out = await _service.fetch(reference);
    if (out.notFound) {
      await _store.clear();
      return false;
    }
    final p = out.payment;
    if (p == null) {
      // Backend unreachable: keep the reference and try again later.
      _offline = true;
      _notify();
      return false;
    }
    await _follow(p);
    return p.isOpen;
  }

  /// Asks the backend for the latest status now.
  Future<void> checkNow() async {
    final current = _payment;
    if (current == null || _checking) return;
    _checking = true;
    _notify();
    try {
      final out = await _service.fetch(current.reference);
      if (out.payment != null) {
        _offline = false;
        await _apply(out.payment!);
      } else if (!out.notFound) {
        _offline = true;
      }
    } finally {
      _checking = false;
      _notify();
    }
  }

  /// Stops checking from this screen. The payment itself is not cancelled:
  /// the reference stays saved, so it resumes next time.
  void stopWatching() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _follow(ShopPayment p) async {
    _offline = false;
    await _apply(p);
  }

  Future<void> _apply(ShopPayment p) async {
    _payment = p;
    if (p.isOpen) {
      await _store.save(p.reference);
      _timer ??= Timer.periodic(pollInterval, (_) => checkNow());
    } else {
      stopWatching();
      await _store.clear();
    }
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    stopWatching();
    super.dispose();
  }
}
