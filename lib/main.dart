import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride, kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:logger/logger.dart';
import 'package:provider/provider.dart';
import 'package:sip_ua/sip_ua.dart';

import 'core/di/inject.dart';
import 'core/managers/sip_call_manager.dart';
import 'core/routes.dart';
import 'core/services/balance_refresh_coordinator.dart';
import 'core/theme.dart';
import 'core/utils/font_licenses.dart';
import 'features/call/presentation/views/call_view.dart';
import 'features/call/presentation/viewmodels/call_viewmodel.dart';
import 'features/calling/presentation/views/calling_view.dart';
import 'features/dialpad/presentation/viewmodels/dialpad_viewmodel.dart';


import 'features/dashboard/presentation/viewmodels/dashboard_viewmodel.dart';
import 'features/shopping/presentation/viewmodels/shopping_viewmodel.dart';
import 'features/home/presentation/viewmodels/posts_viewmodel.dart';
import 'features/utility_bills/presentation/viewmodels/utility_bills_viewmodel.dart';
import 'features/account_summary/presentation/viewmodels/account_summary_viewmodel.dart';
import 'features/dash/presentation/viewmodels/dash_viewmodel.dart';
import 'features/faq/presentation/viewmodels/faq_viewmodel.dart';
import 'features/profile/presentation/viewmodels/profile_summary_viewmodel.dart';
import 'core/managers/call_activity.dart';
import 'core/managers/emergency_call_failures.dart';
import 'features/kyc/presentation/kyc_gate.dart';
import 'features/messaging/push/push_setup.dart';
import 'features/kyc/presentation/kyc_status_controller.dart';
import 'shared/theme/theme_provider.dart';

final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

/// Tells the KYC gate about root navigator changes (see [KycGate]).
final kycGateNavigatorObserver = KycGateNavigatorObserver();

/// Opens the chat whose notification launched the app, once home is shown.
final messagingLaunchObserver = MessagingLaunchObserver(Routes.home);

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerBundledFontLicenses();
  
  Logger.level = Level.all;
  if (kDebugMode && WebRTC.platformIsDesktop) {
    debugDefaultTargetPlatformOverride = TargetPlatform.fuchsia;
  }

  // Initialize dependency injection
  await configureDependencies();

  // Initialize SipCallManager
  final sipHelper = getIt<SIPUAHelper>();
  final balanceRefreshCoordinator = BalanceRefreshCoordinator(
    refreshAccountSummary: () => getIt<AccountSummaryViewModel>().fetchBalance(),
    refreshDialpad: () => getIt<DialpadViewModel>().loadAccountInfo(),
    showRetryingNotice: () {
      final context = navigatorKey.currentContext;
      if (context == null) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Unable to refresh balance. Retrying...'),
          duration: Duration(seconds: 3),
        ),
      );
    },
  );
  // ignore: unused_local_variable
  final sipCallManager = SipCallManager(
    sipHelper,
    navigatorKey,
    getIt<DialpadViewModel>(),
    balanceRefreshCoordinator,
    callActivity: getIt<CallActivity>(),
    emergencyCallFailures: getIt<EmergencyCallFailures>(),
  );

  // Android only; the app works without it if Firebase cannot start.
  await setupMessagingPush(getIt, navigatorKey, messagingLaunchObserver);

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Get dependencies (ensure they are registered in injected.dart)
    final themeProvider = getIt<ThemeProvider>();
    
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: themeProvider),
        ChangeNotifierProvider(create: (_) => getIt<DashboardViewModel>()),
        ChangeNotifierProvider(create: (_) => getIt<ShoppingViewModel>()),
        ChangeNotifierProvider(create: (_) => getIt<PostsViewModel>()),
        ChangeNotifierProvider(create: (_) => getIt<UtilityBillsViewModel>()),
        ChangeNotifierProvider(create: (_) => getIt<DialpadViewModel>()),
        ChangeNotifierProvider(create: (_) => getIt<AccountSummaryViewModel>()),
        ChangeNotifierProvider(create: (_) => getIt<FaqViewModel>()),
        ChangeNotifierProvider(create: (_) => getIt<DashViewModel>()),
        ChangeNotifierProvider(create: (_) => getIt<ProfileSummaryViewModel>()),
        ChangeNotifierProvider(create: (_) => getIt<CallViewModel>()),
        ChangeNotifierProvider<KycStatusController>.value(
            value: getIt<KycStatusController>()),
      ],
      child: Consumer<ThemeProvider>(
        builder: (context, theme, child) {
          return MaterialApp(
            navigatorKey: navigatorKey,
            navigatorObservers: [kycGateNavigatorObserver, messagingLaunchObserver],
            title: 'Super App',
            debugShowCheckedModeBanner: false,
        
            theme: WunzaTheme.lightTheme,
            darkTheme: WunzaTheme.darkTheme,
            themeMode: theme.themeMode,
            initialRoute: Routes.root,
            routes: Routes.routes,
            builder: (context, child) => KycGate(
              navigatorKey: navigatorKey,
              callActive: getIt<CallActivity>(),
              emergencyCallFailures: getIt<EmergencyCallFailures>(),
              navigatorObserver: kycGateNavigatorObserver,
              child: child ?? const SizedBox.shrink(),
            ),
            onGenerateRoute: (settings) {
              if (settings.name == Routes.calling) {
                 final args = settings.arguments;
                 if (args is Call) {
                   return MaterialPageRoute(
                     builder: (context) => CallView(call: args),
                   );
                 } else if (args is int) {
                   return MaterialPageRoute(
                     builder: (context) => CallingView(initialIndex: args),
                   );
                 }
                 // Default fallback if no args or invalid args
                 return MaterialPageRoute(
                   builder: (context) => const CallingView(),
                 );
              }
              return null;
            },
          );
        },
      ),
    );
  }
}
