import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvvm_sip_demo/core/managers/sip_keep_alive.dart';
import 'package:sip_ua/sip_ua.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> pings;
  late bool connected;

  SipKeepAlive make() => SipKeepAlive(
        SIPUAHelper(),
        sendPing: pings.add,
        isConnected: () => connected,
      )..target = 'sip:sip.example.com';

  RegistrationState reg(RegistrationStateEnum s) => RegistrationState(state: s);

  setUp(() {
    pings = [];
    connected = true;
  });

  test('pings every 60 seconds while registered, well inside the 2-minute idle limit', () {
    fakeAsync((async) {
      final k = make();
      k.registrationStateChanged(reg(RegistrationStateEnum.REGISTERED));
      async.elapse(const Duration(seconds: 59));
      expect(pings, isEmpty);
      async.elapse(const Duration(seconds: 1));
      expect(pings, ['sip:sip.example.com']);
      async.elapse(const Duration(seconds: 120));
      expect(pings, hasLength(3));
      k.dispose();
    });
  });

  test('does nothing before the line is registered', () {
    fakeAsync((async) {
      final k = make();
      async.elapse(const Duration(minutes: 5));
      expect(pings, isEmpty);
      expect(k.isRunning, isFalse);
      k.dispose();
    });
  });

  test('a registration refresh does not start a second timer', () {
    fakeAsync((async) {
      final k = make();
      k.registrationStateChanged(reg(RegistrationStateEnum.REGISTERED));
      k.registrationStateChanged(reg(RegistrationStateEnum.REGISTERED));
      async.elapse(const Duration(seconds: 60));
      expect(pings, hasLength(1));
      k.dispose();
    });
  });

  for (final s in [RegistrationStateEnum.UNREGISTERED, RegistrationStateEnum.REGISTRATION_FAILED]) {
    test('stops on $s', () {
      fakeAsync((async) {
        final k = make();
        k.registrationStateChanged(reg(RegistrationStateEnum.REGISTERED));
        k.registrationStateChanged(reg(s));
        async.elapse(const Duration(minutes: 5));
        expect(pings, isEmpty);
        expect(k.isRunning, isFalse);
        k.dispose();
      });
    });
  }

  test('stops when the connection closes and restarts on the next registration', () {
    fakeAsync((async) {
      final k = make();
      k.registrationStateChanged(reg(RegistrationStateEnum.REGISTERED));
      k.transportStateChanged(TransportState(TransportStateEnum.DISCONNECTED));
      async.elapse(const Duration(minutes: 3));
      expect(pings, isEmpty);
      k.registrationStateChanged(reg(RegistrationStateEnum.REGISTERED));
      async.elapse(const Duration(seconds: 60));
      expect(pings, hasLength(1));
      k.dispose();
    });
  });

  test('skips a ping while the socket is reconnecting', () {
    fakeAsync((async) {
      final k = make();
      k.registrationStateChanged(reg(RegistrationStateEnum.REGISTERED));
      connected = false;
      async.elapse(const Duration(seconds: 60));
      expect(pings, isEmpty);
      connected = true;
      async.elapse(const Duration(seconds: 60));
      expect(pings, hasLength(1));
      k.dispose();
    });
  });

  test('sends nothing until it knows which server to ping', () {
    fakeAsync((async) {
      final k = make()..target = null;
      k.registrationStateChanged(reg(RegistrationStateEnum.REGISTERED));
      async.elapse(const Duration(minutes: 2));
      expect(pings, isEmpty);
      k.dispose();
    });
  });

  test('a failing ping is logged, not thrown, and the next one still goes out', () {
    fakeAsync((async) {
      var calls = 0;
      final k = SipKeepAlive(
        SIPUAHelper(),
        sendPing: (_) {
          calls++;
          if (calls == 1) throw StateError('socket closed');
        },
        isConnected: () => true,
      )..target = 'sip:sip.example.com';
      k.registrationStateChanged(reg(RegistrationStateEnum.REGISTERED));
      async.elapse(const Duration(seconds: 120));
      expect(calls, 2);
      k.dispose();
    });
  });
}
