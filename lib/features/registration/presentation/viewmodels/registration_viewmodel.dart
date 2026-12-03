import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sip_ua/sip_ua.dart';
import '../../domain/entities/sip_user.dart';
import '../../domain/usecases/register_user.dart';
import '../../../../core/utils/result.dart';
import '../../../../core/services/otp_auth_service.dart';
import '../../../../users_client.dart';
import '../../../../core/utils/constants.dart';
import '../../../../core/utils/sip_utils.dart';
import '../otp_code.dart';

enum RegistrationStep {
  phoneInput,
  otpInput,
  registering,
  completed,
}

class RegistrationViewModel extends ChangeNotifier {
  final RegisterUser registerUserUseCase;
  final OtpAuthService authService;
  final UsersClient usersClient;
  final SIPUAHelper sipHelper;

  RegistrationViewModel(
    this.registerUserUseCase,
    this.authService,
    this.usersClient,
    this.sipHelper, {
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  /// How long before another code can be requested.
  static const resendCooldown = Duration(seconds: 60);

  static const msgVerifying = 'Verifying your number...';
  static const msgVerified = 'Phone number verified successfully!';
  static const msgInvalid = 'That code is incorrect. Please check and try again.';
  static const msgExpired = 'This verification code has expired. Request a new one.';
  static const msgNetwork =
      'Unable to verify your code. Check your connection and try again.';
  static const msgNoSession =
      'Your verification session has ended. Request a new code.';

  final DateTime Function() _now;

  RegistrationState? _registrationState;
  bool _isLoading = false;
  String? _errorMessage;
  String? _statusMessage;
  SipUser? _currentUser;
  RegistrationStep _currentStep = RegistrationStep.phoneInput;
  String? _tempPhone;
  Timer? _registrationTimeout;

  bool _verifying = false;
  bool _otpVerified = false;
  bool _resending = false;
  String? _rejectedCode;
  DateTime? _resendAvailableAt;

  RegistrationState? get registrationState => _registrationState;
  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;
  String? get statusMessage => _statusMessage;
  SipUser? get currentUser => _currentUser;
  RegistrationStep get currentStep => _currentStep;

  /// A code is being checked with the server.
  bool get isVerifying => _verifying;

  /// The server accepted the code (shown while the line is set up).
  bool get otpVerified => _otpVerified;
  bool get isResending => _resending;

  /// The code the server last rejected; it is not sent again unchanged.
  String? get rejectedCode => _rejectedCode;

  /// Where the code was sent, e.g. "+263 77 ••• 4567".
  String? get maskedPhone =>
      _tempPhone == null ? null : maskPhone(authService.normalizeNumber(_tempPhone!));

  /// Time left before "Resend code" is allowed (zero when allowed).
  Duration get resendWait {
    final at = _resendAvailableAt;
    if (at == null) return Duration.zero;
    final left = at.difference(_now());
    return left.isNegative ? Duration.zero : left;
  }

  @override
  void dispose() {
    _registrationTimeout?.cancel();
    super.dispose();
  }

  // Step 1: Send OTP
  Future<void> sendOtp(String phone) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    debugPrint('--- Registration Flow: Sending OTP to $phone ---');
    final success = await authService.sendWhatsappOtp(phone);

    _isLoading = false;
    if (success) {
      debugPrint('--- Registration Flow: OTP Sent Successfully ---');
      _tempPhone = phone;
      _currentStep = RegistrationStep.otpInput;
      _rejectedCode = null;
      _resendAvailableAt = _now().add(resendCooldown);
    } else {
      debugPrint('--- Registration Flow: Failed to Send OTP ---');
      _errorMessage = 'Failed to send OTP. Please try again.';
    }
    notifyListeners();
  }

  /// Requests a new code once [resendWait] has run out.
  Future<void> resendOtp() async {
    final phone = _tempPhone;
    if (phone == null || _resending || _verifying || resendWait > Duration.zero) {
      return;
    }
    _resending = true;
    _errorMessage = null;
    notifyListeners();
    final success = await authService.sendWhatsappOtp(phone);
    _resending = false;
    if (success) {
      _rejectedCode = null;
      _resendAvailableAt = _now().add(resendCooldown);
      _statusMessage = 'A new code is on its way to your WhatsApp.';
    } else {
      _errorMessage = 'Could not send a new code. Please try again.';
    }
    notifyListeners();
  }

  /// Checks [code] with the server as soon as it is complete. Called on every
  /// change of the OTP field; ignores incomplete codes, a check already in
  /// progress, and a code the server has just rejected.
  Future<void> submitOtp(String code) async {
    if (code.length != otpLength || !RegExp(r'^\d+$').hasMatch(code)) return;
    if (_verifying || code == _rejectedCode) return;
    if (_currentStep != RegistrationStep.otpInput) return;
    if (_tempPhone == null) {
      _errorMessage = msgNoSession;
      notifyListeners();
      return;
    }

    _verifying = true;
    _errorMessage = null;
    _statusMessage = msgVerifying;
    notifyListeners();

    debugPrint('--- Registration Flow: Verifying OTP ---');
    final result = await authService.verifyOtpCode(_tempPhone!, code);
    final credentials = result.credentials;

    if (credentials == null) {
      debugPrint('--- Registration Flow: OTP not accepted (${result.failure?.name}) ---');
      _verifying = false;
      _statusMessage = null;
      switch (result.failure) {
        case OtpFailure.network:
          _errorMessage = msgNetwork; // same code may be retried
        case OtpFailure.expired:
          _rejectedCode = code;
          _errorMessage = msgExpired;
        case OtpFailure.noSession:
          _errorMessage = msgNoSession;
        case OtpFailure.invalid:
        case null:
          _rejectedCode = code;
          _errorMessage = msgInvalid;
      }
      notifyListeners();
      return;
    }
    debugPrint('--- Registration Flow: OTP verified ---');
    _verifying = false;
    _otpVerified = true;
    _rejectedCode = null;

    final username = credentials['username']!;
    final password = credentials['password']!;

    try {
      _currentStep = RegistrationStep.registering;
      _statusMessage = 'Connecting to phone service...';
      _isLoading = false;
      notifyListeners();

      debugPrint('--- Registration Flow: Fetching SIP config... ---');
      final sipConfig = await SipUtils.fetchSipConfig(usersClient);
      final domain = sipConfig.domain;
      final wsUrl = sipConfig.wsUrl;
      final originUrl = sipConfig.originUrl;
      debugPrint('--- Registration Flow: Domain: $domain ---');
      debugPrint('--- Registration Flow: WebSocket URL: $wsUrl ---');
      debugPrint('--- Registration Flow: Origin URL: $originUrl ---');

      final sipUri = '$username@$domain';
      debugPrint('--- Registration Flow: Constructing SIP User: $sipUri ---');

      final user = SipUser(
        wsUrl: wsUrl,
        selectedTransport: TransportType.WS,
        wsExtraHeaders: {
          'Origin': originUrl,
        },
        sipUri: sipUri,
        port: AppConstants.port,
        displayName: username,
        password: password,
        authUser: username,
      );

      debugPrint('--- Registration Flow: Initiating SIP Registration... ---');
      final result = await registerUserUseCase.call(user);

      _isLoading = false;

      if (result is Success) {
        debugPrint('--- Registration Flow: Registration Initiated Successfully ---');
        _currentUser = user;
        _errorMessage = null;
        _statusMessage = 'Registering your line...';
        _beginSipRegistrationWatch();
      } else if (result is Failure) {
        debugPrint(
            '--- Registration Flow: Registration Failed: ${result.message} ---');
        _errorMessage = result.message;
        _currentStep = RegistrationStep.otpInput;
      }
    } catch (e) {
      debugPrint('--- Registration Flow: Exception: $e ---');
      _isLoading = false;
      _errorMessage = 'Registration failed: ${e.toString()}';
      _currentStep = RegistrationStep.otpInput;
    }

    notifyListeners();
  }

  void _beginSipRegistrationWatch() {
    _registrationTimeout?.cancel();

    if (sipHelper.registered) {
      _completeSipRegistration();
      return;
    }

    _registrationTimeout = Timer(const Duration(seconds: 45), () {
      if (_currentStep != RegistrationStep.registering) return;
      _errorMessage ??=
          'Phone service setup is taking too long. Check your network, then tap Retry.';
      _statusMessage = 'Connection timed out.';
      notifyListeners();
    });
  }

  void _completeSipRegistration() {
    _registrationTimeout?.cancel();
    _currentStep = RegistrationStep.completed;
    _errorMessage = null;
    _statusMessage = null;
    notifyListeners();
  }

  Future<void> retrySipRegistration() async {
    final user = _currentUser;
    if (user == null) {
      _errorMessage = 'Missing account details. Please verify OTP again.';
      _currentStep = RegistrationStep.otpInput;
      notifyListeners();
      return;
    }

    _errorMessage = null;
    _statusMessage = 'Retrying phone service connection...';
    _currentStep = RegistrationStep.registering;
    notifyListeners();

    final result = await registerUserUseCase.call(user);
    if (result is Success) {
      _beginSipRegistrationWatch();
    } else if (result is Failure) {
      _errorMessage = result.message;
      notifyListeners();
    }
  }

  void skipToApp() {
    _registrationTimeout?.cancel();
    _currentStep = RegistrationStep.completed;
    _statusMessage = null;
    notifyListeners();
  }

  void updateRegistrationState(RegistrationState state) {
    _registrationState = state;

    if (state.state == RegistrationStateEnum.REGISTERED) {
      debugPrint('--- Registration Flow: SIP Registered! ---');
      _completeSipRegistration();
    } else if (state.state == RegistrationStateEnum.REGISTRATION_FAILED) {
      debugPrint('--- Registration Flow: SIP Registration Failed! ---');
      if (_currentStep == RegistrationStep.registering) {
        _errorMessage =
            'Could not register for calls. Check your network and tap Retry, or continue to the app.';
        _statusMessage = 'Phone registration failed.';
        notifyListeners();
      }
    }
  }

  void updateTransportState(TransportState state) {
    if (_currentStep != RegistrationStep.registering) return;

    switch (state.state) {
      case TransportStateEnum.CONNECTING:
        _statusMessage = 'Connecting to phone server...';
        break;
      case TransportStateEnum.CONNECTED:
        _statusMessage = 'Connected. Registering your line...';
        break;
      case TransportStateEnum.DISCONNECTED:
        _statusMessage = 'Disconnected from phone server.';
        if (state.cause != null) {
          _errorMessage =
              'Could not connect to the phone server. Check your network and tap Retry.';
        }
        break;
      default:
        break;
    }
    notifyListeners();
  }

  void clearError() {
    _errorMessage = null;
    notifyListeners();
  }

  void reset() {
    _registrationTimeout?.cancel();
    _currentStep = RegistrationStep.phoneInput;
    _tempPhone = null;
    _errorMessage = null;
    _statusMessage = null;
    _isLoading = false;
    _verifying = false;
    _otpVerified = false;
    _resending = false;
    _rejectedCode = null;
    _resendAvailableAt = null;
    notifyListeners();
  }
}
