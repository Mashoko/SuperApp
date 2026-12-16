import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sip_ua/sip_ua.dart';

/// Keeps the SIP WebSocket from being closed as idle.
///
/// The connection to the SIP server is dropped after about two minutes with
/// no traffic (close code 1006, followed by a reconnect and a new REGISTER).
/// An incoming call that arrives in that gap can be missed, and call audio
/// does not travel over this socket, so a long call is idle too.
///
/// While the line is registered this sends a SIP OPTIONS request to the
/// server every [interval]. The request and the server's reply keep the
/// connection busy. Pinging stops when the line unregisters, registration
/// fails or the connection closes.
class SipKeepAlive implements SipUaHelperListener {
  SipKeepAlive(
    SIPUAHelper helper, {
    this.interval = const Duration(seconds: 60),
    void Function(String target)? sendPing,
    bool Function()? isConnected,
  })  : _helper = helper,
        _sendPing = sendPing ?? ((target) => helper.sendOptions(target, '', null)),
        _isConnected = isConnected ?? (() => helper.connected) {
    _helper.addSipUaHelperListener(this);
  }

  final SIPUAHelper _helper;
  final void Function(String target) _sendPing;
  final bool Function() _isConnected;

  /// How often to ping. Must stay well under the server's ~120 s idle limit.
  final Duration interval;

  /// The SIP server to ping, for example `sip:localvoip.ai.co.zw`. Set when
  /// the line is registered; nothing is sent while it is null.
  String? target;

  Timer? _timer;

  bool get isRunning => _timer != null;

  void _start() {
    _timer ??= Timer.periodic(interval, (_) => _ping());
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  void _ping() {
    final to = target;
    if (to == null || !_isConnected()) return;
    try {
      _sendPing(to);
    } catch (e) {
      debugPrint('[SipKeepAlive] ping failed: $e');
    }
  }

  void dispose() {
    _stop();
    _helper.removeSipUaHelperListener(this);
  }

  @override
  void registrationStateChanged(RegistrationState state) {
    switch (state.state) {
      case RegistrationStateEnum.REGISTERED:
        _start();
      case RegistrationStateEnum.UNREGISTERED:
      case RegistrationStateEnum.REGISTRATION_FAILED:
        _stop();
      default:
        break;
    }
  }

  @override
  void transportStateChanged(TransportState state) {
    if (state.state == TransportStateEnum.DISCONNECTED) _stop();
  }

  @override
  void callStateChanged(Call call, CallState state) {}
  @override
  void onNewMessage(SIPMessageRequest msg) {}
  @override
  void onNewNotify(Notify ntf) {}
  @override
  void onNewReinvite(ReInvite event) {}
}
