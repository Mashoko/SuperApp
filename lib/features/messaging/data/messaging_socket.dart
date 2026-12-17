import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

enum SocketStatus { offline, connecting, online }

/// One WebSocket to `/ws/messaging` that reconnects by itself.
///
/// It sends the token as the first frame (never in the URL). A 4401 close
/// (bad or expired token) gets one token refresh before the next attempt.
/// Reconnects back off from 1 s to 30 s with jitter, so a server restart is
/// not met by every phone at the same instant.
class MessagingSocket {
  MessagingSocket({
    required this.url,
    required Future<String?> Function() token,
    required Future<String?> Function() refreshToken,
  })  : _token = token,
        _refreshToken = refreshToken;

  final Uri url;
  final Future<String?> Function() _token;
  final Future<String?> Function() _refreshToken;

  final status = ValueNotifier<SocketStatus>(SocketStatus.offline);
  final _events = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get events => _events.stream;

  WebSocket? _ws;
  bool _wanted = false;
  int _attempt = 0;
  Timer? _retry;
  bool _refreshNext = false;
  final _rand = Random();

  bool get isOnline => status.value == SocketStatus.online;

  void start() {
    if (_wanted) return;
    _wanted = true;
    _connect();
  }

  void stop() {
    _wanted = false;
    _retry?.cancel();
    _retry = null;
    _attempt = 0;
    final ws = _ws;
    _ws = null;
    ws?.close(1000);
    status.value = SocketStatus.offline;
  }

  /// Reconnects now instead of waiting for the backoff (app resumed, user pulled to refresh).
  void reconnectNow() {
    if (!_wanted || _ws != null) return;
    _retry?.cancel();
    _retry = null;
    _connect();
  }

  /// Sends [event] when connected. Returns false when it could not be sent.
  bool send(Map<String, dynamic> event) {
    final ws = _ws;
    if (ws == null || !isOnline) return false;
    try {
      ws.add(jsonEncode(event));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _connect() async {
    if (!_wanted || _ws != null) return;
    status.value = SocketStatus.connecting;
    String? token;
    try {
      token = _refreshNext ? await _refreshToken() : await _token();
      token ??= await _refreshToken();
    } catch (_) {
      token = null;
    }
    _refreshNext = false;
    if (!_wanted) return;
    if (token == null) return _scheduleRetry();

    try {
      final ws = await WebSocket.connect(url.toString()).timeout(const Duration(seconds: 15));
      if (!_wanted) {
        ws.close(1000);
        return;
      }
      _ws = ws;
      ws.pingInterval = const Duration(seconds: 25);
      ws.add(jsonEncode({'type': 'auth', 'token': token}));
      ws.listen(
        (raw) => _onFrame(raw),
        onDone: () => _onClosed(ws),
        onError: (_) => _onClosed(ws),
        cancelOnError: true,
      );
    } catch (_) {
      _scheduleRetry();
    }
  }

  void _onFrame(Object? raw) {
    if (raw is! String) return;
    Map<String, dynamic> ev;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      ev = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return;
    }
    if (ev['type'] == 'ready') {
      _attempt = 0;
      status.value = SocketStatus.online;
    }
    _events.add(ev);
  }

  void _onClosed(WebSocket ws) {
    if (!identical(_ws, ws)) return;
    _ws = null;
    if (ws.closeCode == 4401) _refreshNext = true;
    status.value = SocketStatus.offline;
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (!_wanted) {
      status.value = SocketStatus.offline;
      return;
    }
    status.value = SocketStatus.offline;
    _retry?.cancel();
    final base = min(30, 1 << min(_attempt, 5)); // 1, 2, 4, 8, 16, 30 s
    _attempt++;
    final ms = (base * 1000 * (0.5 + _rand.nextDouble() / 2)).round();
    _retry = Timer(Duration(milliseconds: ms), _connect);
  }

  void dispose() {
    stop();
    _events.close();
    status.dispose();
  }
}
