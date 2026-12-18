import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/messaging_api.dart';
import '../data/messaging_models.dart';

/// What a chat's notification says.
@immutable
class ChatNotification {
  const ChatNotification({required this.conversationId, required this.title, required this.body, this.count = 1});

  final String conversationId;
  final String title;
  final String body;

  /// Unread messages in the chat, shown as "3 new messages" when more than one.
  final int count;

  @override
  bool operator ==(Object other) =>
      other is ChatNotification &&
      other.conversationId == conversationId &&
      other.title == title &&
      other.body == body &&
      other.count == count;

  @override
  int get hashCode => Object.hash(conversationId, title, body, count);

  @override
  String toString() => 'ChatNotification($conversationId, $title, $body, $count)';
}

/// The notification for [c] as [myId] sees it, or null when there should be
/// none: nothing unread (read on another phone, or a stale push), muted,
/// blocked, left, or the newest message is their own.
ChatNotification? notificationFor(ChatConversation c, String myId) {
  final last = c.lastMessage;
  if (last == null || c.unread <= 0 || c.muted || c.blocked || c.left) return null;
  if (last.senderId == myId) return null;
  final text = last.textFor(c, myId);
  final body = c.isGroup && last.system == null ? '${c.nameOf(last.senderId, myId)}: $text' : text;
  return ChatNotification(conversationId: c.id, title: c.title, body: body, count: c.unread);
}

/// The phone side of push: the Firebase token and permission.
abstract class PushPlatform {
  Future<String?> token();
  Stream<String> get onTokenRefresh;

  /// Data of pushes that arrive while the app is open.
  Stream<Map<String, dynamic>> get onForegroundData;

  /// Invalidates this phone's token, so no more pushes reach it.
  Future<void> deleteToken();

  /// Asks to show notifications (Android 13 and later). True when allowed.
  Future<bool> requestPermission();

  String get platformName;
}

/// Shows and clears chat notifications on the phone.
abstract class ChatNotifier {
  Future<void> show(ChatNotification n);
  Future<void> cancel(String conversationId);
  Future<void> cancelAll();
}

/// Registers this phone for Messages pushes and turns each push into a
/// notification built from the chat as the server has it now. Pushes carry
/// no content (see backend/messaging/push.js).
class MessagingPush {
  MessagingPush({
    required MessagingApi api,
    required PushPlatform platform,
    required ChatNotifier notifier,
    required Future<String?> Function() appToken,
    required String? Function(String appToken) userIdOf,
  })  : _api = api,
        _platform = platform,
        _notifier = notifier,
        _appToken = appToken,
        _userIdOf = userIdOf;

  final MessagingApi _api;
  final PushPlatform _platform;
  final ChatNotifier _notifier;
  final Future<String?> Function() _appToken;
  final String? Function(String appToken) _userIdOf;

  final List<StreamSubscription<Object?>> _subs = [];
  bool _askedPermission = false;

  /// Set by [signOut] so a token arriving late does not register this phone
  /// again; cleared by [start].
  bool _signedOut = false;

  static const _timeout = Duration(seconds: 5);

  /// The chat on screen: pushes for it show nothing.
  String? activeConversationId;

  /// Registers this phone with the server and listens for pushes while the
  /// app is open. Call after sign-in; safe to call again.
  Future<void> start() async {
    _signedOut = false;
    if (_subs.isEmpty) {
      _subs
        ..add(_platform.onTokenRefresh.listen((t) => unawaited(_register(t))))
        ..add(_platform.onForegroundData.listen((d) => unawaited(handle(d))));
    }
    try {
      final token = await _platform.token();
      if (token != null) await _register(token);
    } catch (_) {
      // Firebase cannot be reached: onTokenRefresh or the next start registers.
    }
  }

  Future<void> _register(String token) async {
    if (_signedOut || await _appToken() == null) return;
    try {
      await _api.registerDevice(token, _platform.platformName);
    } catch (_) {
      // Offline: the next start (or token refresh) registers again.
    }
  }

  /// Asks for notification permission the first time Messages opens.
  Future<void> askPermissionOnce() async {
    if (_askedPermission) return;
    _askedPermission = true;
    try {
      await _platform.requestPermission();
    } catch (_) {}
  }

  /// One push: fetches the chat and shows, updates or clears its notification.
  Future<void> handle(Map<String, dynamic> data) async {
    if (data['type'] != 'message') return;
    final id = data['conversationId'];
    if (id is! String || id.isEmpty) return;
    if (id == activeConversationId) return;
    final token = await _appToken();
    final myId = token == null ? null : _userIdOf(token);
    if (myId == null) return;
    ChatConversation conv;
    try {
      conv = await _api.conversation(id);
    } catch (_) {
      // No connection to fetch it: say only that something arrived.
      await _notifier.show(ChatNotification(conversationId: id, title: 'Messages', body: 'New message'));
      return;
    }
    final n = notificationFor(conv, myId);
    if (n == null) {
      await _notifier.cancel(id);
    } else {
      await _notifier.show(n);
    }
  }

  /// A chat was opened: its notification has been seen.
  Future<void> opened(String conversationId) => _notifier.cancel(conversationId);

  /// Before signing out: stop pushes to this phone. Deleting the Firebase
  /// token works even when the server cannot be reached.
  Future<void> signOut() async {
    _signedOut = true;
    try {
      final token = await _platform.token().timeout(_timeout);
      if (token != null) await _api.unregisterDevice(token).timeout(_timeout);
    } catch (_) {}
    try {
      await _platform.deleteToken().timeout(_timeout);
    } catch (_) {}
    await _notifier.cancelAll();
  }

  Future<void> dispose() async {
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
  }
}
