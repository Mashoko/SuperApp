import 'dart:async';
import 'dart:math' show Random;

import 'package:random_string/random_string.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../di/inject.dart';
import '../utils/constants.dart';
import 'backend_session_service.dart';
import '../../features/kyc/presentation/kyc_status_controller.dart';
import '../utils/crypto_utils.dart';

import '../../users_client.dart';
import '../../generated/users.pb.dart' as users;
import 'package:mvvm_sip_demo/features/messaging/push/push_setup.dart';

/// Handles GSM + WhatsApp OTP auth using the gRPC UsersClient.
///
/// Flow:
/// 1) sendWhatsappOtp() generates a secure password and stores it temporarily
///    (temp_gsm, temp_username, temp_password) and calls sendWhatsAppOTP.
/// 2) verifyOtp() reads the temp data, calls createAccount() with the
///    pre-generated password and OTP as verificationCode, and on success
///    persists final credentials (sip_username, sip_password).
class OtpAuthService {
  final UsersClient client;

  OtpAuthService(this.client);

  // ---------------------
  // Public API
  // ---------------------

  /// Normalize a Zimbabwe GSM number into +263XXXXXXXXX
  /// Accepts formats: +263..., 0..., 77..., 077..., spaces tolerated.
  String normalizeNumber(String input) {
    var s = input.replaceAll(' ', '').trim();
    if (s.startsWith('+263')) return s;
    if (s.startsWith('0')) return '+263${s.substring(1)}';
    if (s.startsWith('263')) return '+$s';
    if (RegExp(r'^(7[1378]\d*)$').hasMatch(s)) return '+263$s';
    // fallback: just prefix +263
    return '+263$s';
  }

  /// Generate a 16-char password: 8 digits + 8 letters (matches CLI).
  /// This becomes the SIP account password, so it uses a cryptographically
  /// secure generator (random_string's default is dart:math Random()).
  static String _generatePassword() {
    final secure = CoreRandomProvider.from(Random.secure());
    return randomNumeric(8, provider: secure) + randomAlpha(8, provider: secure);
  }

  /// Send WhatsApp OTP to the given GSM number and pre-generate a password.
  /// Returns true if the OTP call appears successful.
  Future<bool> sendWhatsappOtp(String gsm) async {
    try {
      final normalized = normalizeNumber(gsm);
      final username = normalized;
      final phone = normalized;

      // Generate and persist temporary credentials
      final generatedPassword = _generatePassword();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('temp_gsm', phone);
      await prefs.setString('temp_username', username);
      await prefs.setString('temp_password', generatedPassword);

      final resp = await client.sendWhatsAppOTP(
        username: username,
        phone: phone,
      );

      return _isOtpSent(resp);
    } catch (_) {
      return false;
    }
  }

  /// Verify OTP by calling createAccount(...) using the pre-generated password.
  /// On success returns { 'username': ..., 'password': ... } (password being
  /// the locally-generated password). Returns null on failure.
  Future<Map<String, String>?> verifyOtp(String gsm, String otp) async =>
      (await verifyOtpCode(gsm, otp)).credentials;

  /// Like [verifyOtp], and says why it failed. The code itself is checked by
  /// the Afri Com user service (CreateAccount); nothing is decided locally.
  Future<OtpVerifyResult> verifyOtpCode(String gsm, String otp) async {
    try {
      final prefs = await SharedPreferences.getInstance();

      // Load pre-generated values (must exist from sendWhatsappOtp)
      final tempPassword = prefs.getString('temp_password');
      final tempUsername = prefs.getString('temp_username');
      final tempGsm = prefs.getString('temp_gsm');

      if (tempPassword == null || tempUsername == null || tempGsm == null) {
        // Missing prereq; user must request OTP first
        return const OtpVerifyResult.failed(OtpFailure.noSession);
      }

      final trimmedOtp = otp.trim();
      if (trimmedOtp.isEmpty) return const OtpVerifyResult.failed(OtpFailure.invalid);

      // Use stored values (single source of truth). The user could re-type a
      // different phone in the UI — ignore that and use the stored GSM/username.
      final resp = await client.createAccount(
        username: tempUsername,
        password: tempPassword,
        verificationCode: trimmedOtp,
      );

      if (!_didSucceed(resp)) {
        return OtpVerifyResult.failed(_classifyOtpFailure(resp));
      }

      // Determine final username (server may override)
      final finalUsername =
          resp.username.isNotEmpty ? resp.username : tempUsername;


      // Persist final credentials (consider moving to secure storage in prod)
      await prefs.setString(AppConstants.keyAuthUser, finalUsername);
      await prefs.setString(AppConstants.keyPassword, tempPassword);

      // Clear temporary values
      await prefs.remove('temp_gsm');
      await prefs.remove('temp_username');
      await prefs.remove('temp_password');

      // Drop any previous account's backend token, then start a session
      // fire-and-forget: login must not wait on the backend. If this fails,
      // AuthedHttpClient starts one before its next request.
      if (getIt.isRegistered<BackendSessionService>()) {
        final session = getIt<BackendSessionService>();
        await session.clear();
        // Register this phone for Messages pushes once the new session exists.
        unawaited(session.refresh().then((_) => startMessagingPush()));
      }
      if (getIt.isRegistered<KycStatusController>()) {
        final kyc = getIt<KycStatusController>();
        kyc.clear();
        unawaited(kyc.refresh());
      }

      return OtpVerifyResult.verified({
        'username': finalUsername,
        'password': tempPassword,
      });
    } catch (_) {
      return const OtpVerifyResult.failed(OtpFailure.network);
    }
  }

  /// Return stored SIP credentials (null if none).
  Future<Map<String, String>?> getStoredCredentials() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final username = prefs.getString(AppConstants.keyAuthUser);
      final password = prefs.getString(AppConstants.keyPassword);

      if (username == null || password == null) return null;
      return {'username': username, 'password': password};
    } catch (_) {
      return null;
    }
  }

  /// Display name saved at registration, or null.
  Future<String?> getStoredDisplayName() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final name = prefs.getString(AppConstants.keyDisplayName)?.trim();
      return (name == null || name.isEmpty) ? null : name;
    } catch (_) {
      return null;
    }
  }

  /// Remove stored SIP credentials (logout).
  Future<void> clearStoredCredentials() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(AppConstants.keyAuthUser);
    await prefs.remove(AppConstants.keyPassword);
    // While the session still exists: stop Messages pushes to this phone.
    await stopMessagingPush();
    if (getIt.isRegistered<BackendSessionService>()) {
      await getIt<BackendSessionService>().clear();
    }
    if (getIt.isRegistered<KycStatusController>()) {
      getIt<KycStatusController>().clear();
    }
  }

  /// Fetch full account summary (alias, balance, domain, status).
  Future<Map<String, dynamic>?> fetchAccountSummary(String username, {String? password}) async {
    try {
      print('--- Account Summary: Fetching for $username (hasPassword: ${password != null}) ---');
      
      String? passwordToSend = password;
      // if (password != null) {
      //   // Compute SIP Password Hash: MD5(username:domain:password)
      //   // Using default domain for now. In ideal flow we might query getDomainForPackageID first.
      //   final domain = AppConstants.sipDomain;
      //   passwordToSend = CryptoUtils.md5Hash('$username:$domain:$password');
      //   print('--- Account Summary: Computed MD5 Hash for/using $domain ---');
      // }

      
      // Try 1: Fetch balance with original username (and plain password)
      var balanceResp = await client.getAccountBalance(username: username, password: passwordToSend);
      print('--- Account Summary: Balance Resp (Original): ${balanceResp.toProto3Json()} ---');

      // Try 2: If failed, try stripping '+' from username
      if (!_didSucceed(balanceResp) && username.startsWith('+')) {
         final altUsername = username.replaceFirst('+', '');
         print('--- Account Summary: Retrying Balance with $altUsername ... ---');
         final altResp = await client.getAccountBalance(username: altUsername, password: passwordToSend);
         print('--- Account Summary: Balance Resp (Alt): ${altResp.toProto3Json()} ---');
         if (_didSucceed(altResp)) {
           balanceResp = altResp;
         }
      }

      if (!_didSucceed(balanceResp)) {
        print('--- Account Summary: Balance fetch failed (Final) ---');
        // Continue to try fetching alias anyway to debug auth vs endpoint issue
      }

      // Fetch alias separately to be sure
      String alias = balanceResp.alias; 
      // If we failed balance, alias is likely empty, but let's try getAliasNumber explicitly
      
      try {
          print('--- Account Summary: Fetching Alias explicitly... ---');
          // Try with original username
          var aliasResp = await client.getAliasNumber(username: username, password: passwordToSend);
          print('--- Account Summary: Alias Resp (Original): ${aliasResp.toProto3Json()} ---');
          
          // Retry alias with alt username if needed
          if (aliasResp.alias.isEmpty && username.startsWith('+')) {
             final altUsername = username.replaceFirst('+', '');
             print('--- Account Summary: Retrying Alias with $altUsername ... ---');
             final altAliasResp = await client.getAliasNumber(username: altUsername, password: passwordToSend);
             print('--- Account Summary: Alias Resp (Alt): ${altAliasResp.toProto3Json()} ---');
             if (altAliasResp.alias.isNotEmpty) {
                aliasResp = altAliasResp;
             }
          }

          if (aliasResp.alias.isNotEmpty) {
            alias = aliasResp.alias;
          }
      } catch (e) {
          print('--- Account Summary: Alias fetch error: $e ---');
      }

      // If both failed, return null
      if (!_didSucceed(balanceResp) && alias.isEmpty) {
         return null;
      }

      return {
        'username': balanceResp.username.isNotEmpty ? balanceResp.username : username,
        'alias': alias,
        'balance': balanceResp.balance,
        // false when only the alias lookup worked: 'balance' is then the
        // proto default 0, not a real balance.
        'balanceOk': _didSucceed(balanceResp),
        'domain': balanceResp.domain,
        'status': balanceResp.status,
      };
    } catch (_) {
      return null;
    }
  }

  // ---------------------
  // Internal helpers
  // ---------------------

  /// UsersClient turns transport errors into 'Local client error'; anything
  /// else is the server's answer. Afri Com sends no error codes, so an expired
  /// code is recognised from its message text.
  OtpFailure _classifyOtpFailure(users.response resp) {
    final local = resp.hasError() &&
        resp.error.localizedDescription == 'Local client error';
    if (local) return OtpFailure.network;
    final text = resp.hasError()
        ? '${resp.error.localizedDescription} ${resp.error.debugDescription}'
            .toLowerCase()
        : '';
    if (text.contains('expir')) return OtpFailure.expired;
    return OtpFailure.invalid;
  }

  /// Decide whether OTP send call succeeded (tolerates backend inconsistencies).
  bool _isOtpSent(users.response resp) {
    return resp.status == users.Status.SUCCESS ||
        resp.status == users.Status.INFORMATION ||
        resp.hasSuccess();
  }

  /// Decide whether createAccount/getAccountBalance succeeded (tolerant).
  bool _didSucceed(users.response resp) {
    return resp.status == users.Status.SUCCESS ||
        resp.status == users.Status.INFORMATION ||
        resp.hasSuccess() ||
        resp.status == users.Status.ERROR; // accept "ERROR" if backend uses it for updates
  }
}


/// Why an OTP was not accepted.
enum OtpFailure {
  /// Wrong code (or any other server rejection).
  invalid,

  /// The server said the code expired.
  expired,

  /// The server could not be reached.
  network,

  /// No OTP was requested on this device (or its data was cleared).
  noSession,
}

class OtpVerifyResult {
  const OtpVerifyResult.verified(Map<String, String> this.credentials)
      : failure = null;
  const OtpVerifyResult.failed(OtpFailure this.failure) : credentials = null;

  final Map<String, String>? credentials;
  final OtpFailure? failure;

  bool get ok => credentials != null;
}
