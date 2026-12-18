import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/services/backend_session_service.dart';
import '../messaging_module.dart';
import '../presentation/messaging_controller.dart';
import 'messaging_push.dart';

/// [PushPlatform] on Firebase Cloud Messaging (Android).
///
/// Uses the classic registration token. firebase_messaging 17 deprecates it in
/// favour of register()/onRegistered, which hand out an installation id that
/// needs a different send target on the server. The token API still works and
/// is what backend/messaging/push.js sends to (checked against FCM's
/// validate-only mode). Moving both sides over is a later change.
// ignore_for_file: deprecated_member_use
class FirebasePushPlatform implements PushPlatform {
  FirebaseMessaging get _fm => FirebaseMessaging.instance;

  @override
  Future<String?> token() => _fm.getToken();

  @override
  Stream<String> get onTokenRefresh => _fm.onTokenRefresh;

  @override
  Stream<Map<String, dynamic>> get onForegroundData => FirebaseMessaging.onMessage.map((m) => m.data);

  @override
  Future<void> deleteToken() => _fm.deleteToken();

  @override
  Future<bool> requestPermission() async {
    final s = await _fm.requestPermission();
    return s.authorizationStatus == AuthorizationStatus.authorized ||
        s.authorizationStatus == AuthorizationStatus.provisional;
  }

  @override
  String get platformName => 'android';
}

/// [ChatNotifier] on flutter_local_notifications: one notification per chat,
/// replaced as new messages arrive. Message text is hidden on the lock screen.
class LocalChatNotifier implements ChatNotifier {
  LocalChatNotifier([FlutterLocalNotificationsPlugin? plugin]) : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;

  static const _channel = AndroidNotificationChannel(
    'messages',
    'Messages',
    description: 'New messages in your chats',
    importance: Importance.high,
  );

  /// Must run once per isolate before [show]. [onOpen] gets the chat id of a
  /// tapped notification while the app is running.
  Future<void> init({void Function(String conversationId)? onOpen}) async {
    await _plugin.initialize(
      settings: const InitializationSettings(android: AndroidInitializationSettings('ic_stat_message')),
      onDidReceiveNotificationResponse: (r) {
        final id = r.payload;
        if (id != null && id.isNotEmpty) onOpen?.call(id);
      },
    );
    await _plugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(_channel);
  }

  /// The chat whose notification started the app, if one did.
  Future<String?> launchedFrom() async {
    final d = await _plugin.getNotificationAppLaunchDetails();
    if (d == null || !d.didNotificationLaunchApp) return null;
    final id = d.notificationResponse?.payload;
    return id == null || id.isEmpty ? null : id;
  }

  @override
  Future<void> show(ChatNotification n) => _plugin.show(
        id: notificationIdFor(n.conversationId),
        title: n.title,
        body: n.body,
        payload: n.conversationId,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            _channel.id,
            _channel.name,
            channelDescription: _channel.description,
            importance: Importance.high,
            priority: Priority.high,
            category: AndroidNotificationCategory.message,
            visibility: NotificationVisibility.private,
            icon: 'ic_stat_message',
            subText: n.count > 1 ? '${n.count} new messages' : null,
            number: n.count,
            tag: n.conversationId,
          ),
        ),
      );

  @override
  Future<void> cancel(String conversationId) =>
      _plugin.cancel(id: notificationIdFor(conversationId), tag: conversationId);

  @override
  Future<void> cancelAll() => _plugin.cancelAll();
}

/// A stable notification id for a chat (FNV-1a), the same in every isolate.
int notificationIdFor(String conversationId) {
  var h = 0x811c9dc5;
  for (final c in conversationId.codeUnits) {
    h ^= c;
    h = (h * 0x01000193) & 0xffffffff;
  }
  return h & 0x7fffffff;
}

/// [main]: the app's own session when the app is running (none in the
/// background isolate, which builds its own from stored credentials).
MessagingPush buildMessagingPush(SharedPreferences prefs, ChatNotifier notifier, {BackendSessionService? main}) {
  final session = messagingSession(prefs, main: main);
  return MessagingPush(
    api: buildMessagingApi(session),
    platform: FirebasePushPlatform(),
    notifier: notifier,
    appToken: session.token,
    userIdOf: MessagingController.userIdFromToken,
  );
}

/// Runs in a separate isolate when a push arrives while the app is in the
/// background or closed: nothing from the app's own setup exists here.
@pragma('vm:entry-point')
Future<void> messagingBackgroundHandler(RemoteMessage message) async {
  try {
    await Firebase.initializeApp();
    final notifier = LocalChatNotifier();
    await notifier.init();
    final push = buildMessagingPush(await SharedPreferences.getInstance(), notifier);
    await push.handle(message.data);
  } catch (e) {
    debugPrint('Messages push failed: $e');
  }
}
