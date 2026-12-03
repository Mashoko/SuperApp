import 'dart:async';

import 'package:mvvm_sip_demo/core/services/otp_auth_service.dart';
import 'package:mvvm_sip_demo/core/utils/result.dart';
import 'package:mvvm_sip_demo/features/registration/domain/entities/sip_user.dart';
import 'package:mvvm_sip_demo/features/registration/domain/repositories/registration_repository.dart';
import 'package:mvvm_sip_demo/generated/users.pb.dart' show response;
import 'package:mvvm_sip_demo/users_client.dart';

/// Stands in for the Afri Com user service. Never touches the network.
class FakeAuth extends OtpAuthService {
  FakeAuth() : super(UsersClient(packageId: 'test'));

  int sends = 0;
  bool sendOk = true;
  final verified = <String>[];
  Completer<OtpVerifyResult>? gate;
  OtpVerifyResult next = const OtpVerifyResult.failed(OtpFailure.invalid);

  @override
  Future<bool> sendWhatsappOtp(String gsm) async {
    sends++;
    return sendOk;
  }

  @override
  Future<OtpVerifyResult> verifyOtpCode(String gsm, String otp) async {
    verified.add(otp);
    if (gate != null) return gate!.future;
    return next;
  }
}

class FakeUsersClient extends UsersClient {
  FakeUsersClient() : super(packageId: 'test');
  @override
  Future<response> getDomainForPackageID() async => response();
  @override
  Future<response> getWebsocketUrlFromApi() async => response();
  @override
  Future<response> getOriginUrlFromApi() async => response();
}

class FakeRepo implements RegistrationRepository {
  int registers = 0;
  @override
  Future<Result<void>> register(SipUser user) async {
    registers++;
    return const Success(null);
  }

  @override
  Future<Result<SipUser?>> getSavedUser() async => const Success(null);
  @override
  Future<Result<void>> saveUser(SipUser user) async => const Success(null);
  @override
  Future<Result<void>> unregister() async => const Success(null);
}
