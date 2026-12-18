import 'dart:async';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/services/backend_session_service.dart';
import '../presentation/messaging_controller.dart';
import '../presentation/views/conversation_view.dart';
import 'firebase_push.dart';
import 'messaging_push.dart';

/// Opens a chat whose notification launched the app once the home screen is
/// up. Pushed any earlier, the chat would be the route that auto-login
/// replaces with home, leaving the login screen underneath it.
class MessagingLaunchObserver extends NavigatorObserver {
  MessagingLaunchObserver(this.homeRouteName);

  final String homeRouteName;
  void Function()? _onHome;

  void _check(Route<dynamic>? route) {
    if (route?.settings.name != homeRouteName) return;
    final run = _onHome;
    _onHome = null;
    if (run != null) WidgetsBinding.instance.addPostFrameCallback((_) => run());
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _check(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => _check(newRoute);
}

/// A chat's notification was tapped: shows that chat, unless it is already open.
Future<void> openChatFromNotification(
  MessagingController ctrl,
  GlobalKey<NavigatorState> navigatorKey,
  String conversationId,
) async {
  await ctrl.start();
  if (ctrl.activeConversationId == conversationId) return;
  await navigatorKey.currentState?.push(
    MaterialPageRoute<void>(builder: (_) => ConversationView(conversationId: conversationId, controller: ctrl)),
  );
}

/// Sets up Messages push on Android: Firebase, the background handler,
/// notification taps, and this phone's registration. Never throws: the app
/// works without push.
Future<void> setupMessagingPush(
  GetIt getIt,
  GlobalKey<NavigatorState> navigatorKey,
  MessagingLaunchObserver launchObserver,
) async {
  if (kIsWeb || !Platform.isAndroid) return;
  try {
    await Firebase.initializeApp();
    FirebaseMessaging.onBackgroundMessage(messagingBackgroundHandler);

    final ctrl = getIt<MessagingController>();
    Future<void> openChat(String id) => openChatFromNotification(ctrl, navigatorKey, id);

    final notifier = LocalChatNotifier();
    await notifier.init(onOpen: (id) => unawaited(openChat(id)));
    final push = buildMessagingPush(getIt<SharedPreferences>(), notifier, main: getIt<BackendSessionService>());
    getIt.registerSingleton<MessagingPush>(push);
    ctrl.onActiveConversationChanged = (id) {
      push.activeConversationId = id;
      if (id != null) unawaited(push.opened(id));
    };

    final launchedFrom = await notifier.launchedFrom();
    if (launchedFrom != null) launchObserver._onHome = () => unawaited(openChat(launchedFrom));

    unawaited(push.start());
  } catch (e) {
    debugPrint('Messages push is off: $e');
  }
}

/// After sign-in: registers this phone for the new account's messages.
void startMessagingPush() {
  final getIt = GetIt.instance;
  if (getIt.isRegistered<MessagingPush>()) unawaited(getIt<MessagingPush>().start());
}

/// Before sign-out: stops pushes to this phone and clears its notifications.
Future<void> stopMessagingPush() async {
  final getIt = GetIt.instance;
  if (getIt.isRegistered<MessagingPush>()) await getIt<MessagingPush>().signOut();
}
