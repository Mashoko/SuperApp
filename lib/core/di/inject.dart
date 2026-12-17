import 'package:get_it/get_it.dart';
import 'package:sip_ua/sip_ua.dart';
import '../managers/sip_keep_alive.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../users_client.dart';
import '../../payments_client.dart';
import '../services/otp_auth_service.dart';
import '../services/backend_session_service.dart';
import '../services/authed_http_client.dart';
import '../../features/kyc/presentation/kyc_status_controller.dart';
import '../managers/call_activity.dart';
import '../managers/emergency_call_failures.dart';

import '../../features/registration/data/datasources/registration_local_data_source.dart';
import '../../features/registration/data/repositories/registration_repository_impl.dart';
import '../../features/registration/domain/repositories/registration_repository.dart';
import '../../features/registration/domain/usecases/register_user.dart';
import '../../features/registration/presentation/viewmodels/registration_viewmodel.dart';
import '../../features/call/data/datasources/call_data_source.dart';
import '../../features/call/data/repositories/call_repository_impl.dart';
import '../../features/call/domain/repositories/call_repository.dart';
import '../../features/call/domain/usecases/accept_call.dart';
import '../../features/call/domain/usecases/make_call.dart';
import '../../features/call/domain/usecases/hangup_call.dart';
import '../../features/call/presentation/viewmodels/call_viewmodel.dart';
import '../../features/dialpad/data/datasources/dialpad_local_data_source.dart';
import '../../features/dialpad/data/repositories/dialpad_repository_impl.dart';
import '../../features/dialpad/domain/repositories/dialpad_repository.dart';
import '../../features/dialpad/domain/usecases/save_destination.dart';
import '../../features/dialpad/presentation/viewmodels/dialpad_viewmodel.dart';
import '../../features/login/presentation/viewmodels/login_viewmodel.dart';
import '../../features/account_summary/presentation/viewmodels/account_summary_viewmodel.dart';
import '../../features/dash/presentation/viewmodels/dash_viewmodel.dart';
import '../../features/faq/data/faq_service.dart';
import '../../features/kyc/data/kyc_service.dart';
import '../../features/faq/presentation/viewmodels/faq_viewmodel.dart';
import '../../shared/theme/theme_provider.dart';

// Merged Imports
import '../../services/shopping_service.dart';
import '../../services/posts_service.dart';
import '../../services/payment_service.dart';
import '../../features/shopping/presentation/viewmodels/shop_payment_viewmodel.dart';
import '../../services/utility_bills_service.dart';
import '../../features/dashboard/presentation/viewmodels/dashboard_viewmodel.dart';
import '../../features/shopping/presentation/viewmodels/shopping_viewmodel.dart';
import '../../features/home/presentation/viewmodels/posts_viewmodel.dart';
import '../../features/utility_bills/presentation/viewmodels/utility_bills_viewmodel.dart';
import '../../services/shipping_address_service.dart';
import '../services/proximity_sensor_gateway.dart';
import '../../features/profile/presentation/viewmodels/profile_summary_viewmodel.dart';
import '../../features/messaging/messaging_module.dart';

final getIt = GetIt.instance;

/// True when the registered [KycStatusController] says calls are restricted.
/// Resolved lazily so registration order does not matter.
bool kycRestrictedFromGetIt() =>
    getIt.isRegistered<KycStatusController>() &&
    getIt<KycStatusController>().isRestricted;

Future<void> configureDependencies() async {
  // Core dependencies
  final sharedPreferences = await SharedPreferences.getInstance();
  getIt.registerSingleton<SharedPreferences>(sharedPreferences);
  
  final sipHelper = SIPUAHelper();
  getIt.registerSingleton<SIPUAHelper>(sipHelper);
  // Pings the SIP server while registered so the idle socket is not dropped.
  getIt.registerSingleton<SipKeepAlive>(SipKeepAlive(sipHelper));

  // Data sources
  getIt.registerLazySingleton<RegistrationLocalDataSource>(
    () => RegistrationLocalDataSourceImpl(getIt()),
  );
  getIt.registerLazySingleton<CallDataSource>(
    () => CallDataSourceImpl(getIt()),
  );
  getIt.registerLazySingleton<DialpadLocalDataSource>(
    () => DialpadLocalDataSourceImpl(getIt()),
  );

  // Repositories
  getIt.registerLazySingleton<RegistrationRepository>(
    () => RegistrationRepositoryImpl(getIt(), getIt(),
        keepAlive: getIt<SipKeepAlive>()),
  );
  getIt.registerLazySingleton<CallRepository>(
    () => CallRepositoryImpl(getIt(), getIt()),
  );
  getIt.registerLazySingleton<DialpadRepository>(
    () => DialpadRepositoryImpl(getIt()),
  );

  // Use cases
  // API clients
  getIt.registerLazySingleton<UsersClient>(
    () => UsersClient(packageId: 'org.duri.maswerasei', secure: false),
  );

  // Auth service for WhatsApp OTP
  getIt.registerLazySingleton<OtpAuthService>(
    () => OtpAuthService(getIt<UsersClient>()),
  );

  // Payments gRPC client
  getIt.registerLazySingleton<PaymentsClient>(
    () => PaymentsClient(packageId: 'org.duri.maswerasei', secure: false),
  );

  getIt.registerLazySingleton(() => RegisterUser(getIt()));
  getIt.registerLazySingleton(
    () => MakeCall(
      getIt(),
      isKycRestricted: kycRestrictedFromGetIt,
    ),
  );
  getIt.registerLazySingleton(() => AcceptCall(getIt()));
  getIt.registerLazySingleton<CallActivity>(() => CallActivity());
  getIt.registerLazySingleton<EmergencyCallFailures>(
      () => EmergencyCallFailures());
  getIt.registerLazySingleton(() => HangupCall(getIt()));
  getIt.registerLazySingleton(() => SaveDestination(getIt()));

  // ViewModels
  getIt.registerFactory(
    () => RegistrationViewModel(getIt(), getIt(), getIt(), getIt()),
  );
  getIt.registerFactory(() => CallViewModel(getIt(), getIt(), getIt(), getIt()));
  getIt.registerLazySingleton(() => DialpadViewModel(getIt(), getIt(), getIt<OtpAuthService>(), getIt<DialpadRepository>(), getIt<PaymentsClient>()));
  getIt.registerFactory(() => LoginViewModel(getIt<OtpAuthService>(), getIt<RegisterUser>(), getIt<UsersClient>()));
  getIt.registerLazySingleton(() => AccountSummaryViewModel(getIt<OtpAuthService>(), getIt<PaymentsClient>()));
  getIt.registerLazySingleton(() => FaqService());
  getIt.registerLazySingleton(() => FaqViewModel(getIt<FaqService>()));
  getIt.registerLazySingleton(() => DashViewModel(getIt<FaqViewModel>()));

  // Theme Provider
  getIt.registerSingleton<ThemeProvider>(ThemeProvider(getIt<SharedPreferences>()));

  // --- Merged Dependencies ---
  // Services
  getIt.registerLazySingleton<BackendSessionService>(
      () => BackendSessionService(getIt<SharedPreferences>()));
  getIt.registerLazySingleton<AuthedHttpClient>(
      () => AuthedHttpClient(getIt<BackendSessionService>()));
  getIt.registerLazySingleton<KycService>(
      () => KycService(client: getIt<AuthedHttpClient>()));
  getIt.registerLazySingleton<KycStatusController>(
      () => KycStatusController(getIt<KycService>()));
  getIt<AuthedHttpClient>().onKycRestricted =
      () => getIt<KycStatusController>().markRestricted();
  registerMessaging(getIt);
  getIt.registerLazySingleton<ShoppingService>(
      () => ShoppingService(client: getIt<AuthedHttpClient>()));
  getIt.registerLazySingleton<PostsService>(
      () => PostsService(client: getIt<AuthedHttpClient>()));
  getIt.registerLazySingleton<ShippingAddressService>(
      () => ShippingAddressService(client: getIt<AuthedHttpClient>()));
  getIt.registerLazySingleton<ProximitySensorGateway>(
      () => PackageProximitySensorGateway());
  getIt.registerLazySingleton<UtilityBillsService>(() => UtilityBillsService());
  getIt.registerLazySingleton<ShopPaymentService>(
      () => ShopPaymentService(client: getIt<AuthedHttpClient>()));
  getIt.registerLazySingleton<PendingPaymentStore>(() => PendingPaymentStore());
  // ViewModels
  getIt.registerFactory(() => DashboardViewModel(
      getIt<DialpadViewModel>(), getIt(), getIt()));
  getIt.registerFactory(() => ShoppingViewModel(getIt()));
  getIt.registerFactory(() => ShopPaymentViewModel(
      getIt<ShopPaymentService>(), getIt<PendingPaymentStore>()));
  getIt.registerFactory(() => PostsViewModel(getIt()));
  getIt.registerFactory(() => UtilityBillsViewModel(getIt()));
  getIt.registerFactory(() => ProfileSummaryViewModel(
        getIt<OtpAuthService>(),
        getIt<ShoppingService>(),
        getIt<ShippingAddressService>(),
      ));
}
