import 'package:get_it/get_it.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/services/authed_http_client.dart';
import '../../core/services/backend_session_service.dart';
import 'data/messaging_api.dart';
import 'data/messaging_cache.dart';
import 'data/messaging_socket.dart';
import 'presentation/messaging_controller.dart';

/// Server for Messages. Production uses the main backend and its session.
/// A development build can point at another server, for example a local one:
/// `flutter build linux --dart-define=MESSAGING_BASE=http://127.0.0.1:5000`.
const messagingBase = String.fromEnvironment('MESSAGING_BASE', defaultValue: _mainBase);
const _mainBase = 'https://shop.ai.co.zw';

Uri messagingSocketUrl(String base) {
  final u = Uri.parse(base);
  return u.replace(scheme: u.scheme == 'https' ? 'wss' : 'ws', path: '/ws/messaging');
}

/// The session Messages uses: the app's own for the main server, a separate
/// one for another server (its JWT secret differs).
BackendSessionService messagingSession(SharedPreferences prefs, {BackendSessionService? main}) =>
    messagingBase == _mainBase
        ? (main ?? BackendSessionService(prefs))
        : BackendSessionService(
            prefs,
            sessionUrl: '$messagingBase/api/app-auth/session',
            tokenKey: 'messaging_dev_token',
          );

MessagingApi buildMessagingApi(BackendSessionService session, {AuthedHttpClient? client}) => MessagingApi(
      client: client ?? AuthedHttpClient(session),
      baseUrl: messagingBase,
      token: () async => await session.token() ?? await session.refresh(),
      refreshToken: session.refresh,
    );

void registerMessaging(GetIt getIt) {
  getIt.registerLazySingleton<MessagingController>(() {
    final session = messagingSession(getIt<SharedPreferences>(), main: getIt<BackendSessionService>());
    final client = messagingBase == _mainBase ? getIt<AuthedHttpClient>() : AuthedHttpClient(session);
    return MessagingController(
      api: buildMessagingApi(session, client: client),
      socket: MessagingSocket(
        url: messagingSocketUrl(messagingBase),
        token: session.token,
        refreshToken: session.refresh,
      ),
      cache: MessagingCache(),
      token: () async => await session.token() ?? await session.refresh(),
    );
  });
}
