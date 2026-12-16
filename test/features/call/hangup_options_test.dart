import 'package:flutter_test/flutter_test.dart';
import 'package:mvvm_sip_demo/features/call/data/datasources/call_data_source.dart';

void main() {
  test('ending an answered call sends a plain BYE, not 603 Decline', () {
    expect(hangupOptions(incoming: false, unanswered: false), isNull);
    expect(hangupOptions(incoming: true, unanswered: false), isNull);
  });

  test('cancelling an outgoing call that is still ringing is not a decline', () {
    expect(hangupOptions(incoming: false, unanswered: true), isNull);
  });

  test('rejecting an incoming call that was not answered is 603 Decline', () {
    expect(hangupOptions(incoming: true, unanswered: true), {'status_code': 603});
  });
}
