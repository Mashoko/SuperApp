import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mvvm_sip_demo/features/messaging/data/messaging_api.dart';
import 'package:mvvm_sip_demo/features/messaging/data/messaging_models.dart';
import 'package:mvvm_sip_demo/features/messaging/push/firebase_push.dart' show notificationIdFor;
import 'package:mvvm_sip_demo/features/messaging/push/messaging_push.dart';

const me = 'aaaaaaaaaaaaaaaaaaaaaaaa';
const peer = 'bbbbbbbbbbbbbbbbbbbbbbbb';
const third = 'dddddddddddddddddddddddd';
const convId = 'cccccccccccccccccccccccc';

ChatConversation direct({
  String sender = peer,
  String preview = 'Meet at 4?',
  int unread = 1,
  DateTime? mutedUntil,
  bool blocked = false,
}) =>
    ChatConversation(
      id: convId,
      peer: const ChatUser(id: peer, phone: '+263770000002', displayName: 'Tendai'),
      lastSeq: 5,
      lastMessage: LastMessage(seq: 5, senderId: sender, preview: preview, at: DateTime(2026, 12, 17)),
      unread: unread,
      readSeq: 5 - unread,
      peerDeliveredSeq: 0,
      peerReadSeq: 0,
      lastActivityAt: DateTime(2026, 12, 17),
      mutedUntil: mutedUntil,
      blocked: blocked,
    );

ChatConversation groupChat({LastMessage? last, bool left = false}) => ChatConversation(
      id: convId,
      peer: null,
      type: 'group',
      groupTitle: 'Stock count',
      members: const [
        ChatMember(user: ChatUser(id: me, phone: '+263770000001')),
        ChatMember(user: ChatUser(id: peer, phone: '+263770000002', displayName: 'Tendai')),
        ChatMember(user: ChatUser(id: third, phone: '+263770000003', displayName: 'Rudo')),
      ],
      lastSeq: 9,
      lastMessage: last ?? LastMessage(seq: 9, senderId: third, preview: 'Counted 40 boxes', at: DateTime(2026, 12, 17)),
      unread: 3,
      readSeq: 6,
      peerDeliveredSeq: 0,
      peerReadSeq: 0,
      lastActivityAt: DateTime(2026, 12, 17),
      left: left,
    );

class FakeApi implements MessagingApi {
  ChatConversation? conv;
  Object? fetchError;
  final registered = <List<String>>[];
  final unregistered = <String>[];
  bool serverDown = false;

  @override
  Future<ChatConversation> conversation(String id) async {
    if (fetchError != null) throw fetchError!;
    return conv!;
  }

  @override
  Future<void> registerDevice(String token, String platform) async {
    if (serverDown) throw MessagingApiException(503, 'down');
    registered.add([token, platform]);
  }

  @override
  Future<void> unregisterDevice(String token) async {
    if (serverDown) throw MessagingApiException(503, 'down');
    unregistered.add(token);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakePlatform implements PushPlatform {
  String? currentToken = 'fcm-1';
  final refresh = StreamController<String>.broadcast();
  final data = StreamController<Map<String, dynamic>>.broadcast();
  int deletes = 0;
  int permissionAsks = 0;

  Object? tokenError;
  bool deleteHangs = false;

  @override
  Future<String?> token() async {
    if (tokenError != null) throw tokenError!;
    return currentToken;
  }

  @override
  Stream<String> get onTokenRefresh => refresh.stream;
  @override
  Stream<Map<String, dynamic>> get onForegroundData => data.stream;
  @override
  Future<void> deleteToken() async {
    deletes += 1;
    if (deleteHangs) return Completer<void>().future;
    currentToken = null;
  }

  @override
  Future<bool> requestPermission() async {
    permissionAsks += 1;
    return true;
  }

  @override
  String get platformName => 'android';
}

class FakeNotifier implements ChatNotifier {
  final shown = <ChatNotification>[];
  final cancelled = <String>[];
  int cancelAlls = 0;

  @override
  Future<void> show(ChatNotification n) async => shown.add(n);
  @override
  Future<void> cancel(String conversationId) async => cancelled.add(conversationId);
  @override
  Future<void> cancelAll() async => cancelAlls += 1;
}

Future<void> settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  group('notificationFor', () {
    test('a one-to-one message shows the person and the text', () {
      expect(
        notificationFor(direct(), me),
        const ChatNotification(conversationId: convId, title: 'Tendai', body: 'Meet at 4?'),
      );
    });

    test('a group message names the sender and counts what is unread', () {
      expect(
        notificationFor(groupChat(), me),
        const ChatNotification(conversationId: convId, title: 'Stock count', body: 'Rudo: Counted 40 boxes', count: 3),
      );
    });

    test('a group event is worded for this user, without a sender prefix', () {
      final n = notificationFor(
        groupChat(
          last: LastMessage(
            seq: 9,
            senderId: peer,
            preview: 'Tendai added someone',
            at: DateTime(2026, 12, 17),
            type: 'system',
            system: const ChatSystemEvent(action: 'added', actorId: peer, targetIds: [me]),
          ),
        ),
        me,
      );
      expect(n!.body, 'Tendai added you');
    });

    test('nothing when read already, muted, blocked, left, or the newest is mine', () {
      expect(notificationFor(direct(unread: 0), me), isNull);
      expect(notificationFor(direct(mutedUntil: DateTime.now().add(const Duration(hours: 1))), me), isNull);
      expect(notificationFor(direct(mutedUntil: DateTime.now().subtract(const Duration(hours: 1))), me), isNotNull);
      expect(notificationFor(direct(blocked: true), me), isNull);
      expect(notificationFor(groupChat(left: true), me), isNull);
      expect(notificationFor(direct(sender: me), me), isNull);
    });
  });

  test('a chat always gets the same notification id, a positive 31-bit number', () {
    // FNV-1a of the id, fixed here so a change to the hash is noticed: ids
    // must match across app versions and isolates to replace or clear.
    expect(notificationIdFor(convId), notificationIdFor('cccccccccccccccccccccccc'));
    expect(notificationIdFor(convId), isNot(notificationIdFor(peer)));
    for (final id in [convId, peer, '', 'x']) {
      expect(notificationIdFor(id), inInclusiveRange(0, 0x7fffffff));
    }
    expect(notificationIdFor(''), 0x811c9dc5 & 0x7fffffff);
  });

  group('MessagingPush', () {
    late FakeApi api;
    late FakePlatform platform;
    late FakeNotifier notifier;
    String? appToken;
    late MessagingPush push;

    setUp(() {
      api = FakeApi();
      platform = FakePlatform();
      notifier = FakeNotifier();
      appToken = 'token-for-me';
      push = MessagingPush(
        api: api,
        platform: platform,
        notifier: notifier,
        appToken: () async => appToken,
        userIdOf: (t) => t == 'token-for-me' ? me : null,
      );
    });

    tearDown(() => push.dispose());

    test('registers the phone on start and again when Firebase changes the token', () async {
      await push.start();
      expect(api.registered, [
        ['fcm-1', 'android'],
      ]);
      platform.refresh.add('fcm-2');
      await settle();
      expect(api.registered.last, ['fcm-2', 'android']);
    });

    test('does not register while signed out, and survives the server being down', () async {
      appToken = null;
      await push.start();
      expect(api.registered, isEmpty);
      appToken = 'token-for-me';
      api.serverDown = true;
      await push.start();
      expect(api.registered, isEmpty);
    });

    test('starting offline, when Firebase has no token to give, does not throw', () async {
      platform.tokenError = Exception('SERVICE_NOT_AVAILABLE');
      await push.start();
      expect(api.registered, isEmpty);
      platform.refresh.add('fcm-later');
      await settle();
      expect(api.registered.single, ['fcm-later', 'android']);
    });

    test('a token that arrives during or after sign-out is not registered, until the next sign-in', () async {
      await push.start();
      api.registered.clear();
      await push.signOut();
      platform.refresh.add('fcm-2');
      await settle();
      expect(api.registered, isEmpty);
      platform.currentToken = 'fcm-3';
      await push.start();
      expect(api.registered.single, ['fcm-3', 'android']);
    });

    testWidgets('sign-out finishes even when Firebase never answers', (tester) async {
      platform.deleteHangs = true;
      var done = false;
      unawaited(push.signOut().then((_) => done = true));
      await tester.pump(const Duration(seconds: 20));
      expect(done, isTrue);
      expect(notifier.cancelAlls, 1);
    });

    test('a push fetches the chat and shows its notification', () async {
      api.conv = direct();
      await push.handle({'type': 'message', 'conversationId': convId, 'seq': '5'});
      expect(notifier.shown.single.body, 'Meet at 4?');
    });

    test('a push for a chat already read clears its notification', () async {
      api.conv = direct(unread: 0);
      await push.handle({'type': 'message', 'conversationId': convId, 'seq': '5'});
      expect(notifier.shown, isEmpty);
      expect(notifier.cancelled, [convId]);
    });

    test('without a connection it still says something arrived, with no content', () async {
      api.fetchError = MessagingApiException(503, 'down');
      await push.handle({'type': 'message', 'conversationId': convId, 'seq': '5'});
      expect(notifier.shown.single, const ChatNotification(conversationId: convId, title: 'Messages', body: 'New message'));
    });

    test('ignores pushes for the open chat, unknown kinds, and when signed out', () async {
      api.conv = direct();
      push.activeConversationId = convId;
      await push.handle({'type': 'message', 'conversationId': convId});
      push.activeConversationId = null;
      await push.handle({'type': 'story', 'conversationId': convId});
      await push.handle({'type': 'message'});
      appToken = null;
      await push.handle({'type': 'message', 'conversationId': convId});
      expect(notifier.shown, isEmpty);
    });

    test('pushes that arrive while the app is open are handled too', () async {
      api.conv = direct();
      await push.start();
      platform.data.add({'type': 'message', 'conversationId': convId, 'seq': '5'});
      await settle();
      expect(notifier.shown, hasLength(1));
    });

    test('opening a chat clears its notification', () async {
      await push.opened(convId);
      expect(notifier.cancelled, [convId]);
    });

    test('asks for notification permission only once', () async {
      await push.askPermissionOnce();
      await push.askPermissionOnce();
      expect(platform.permissionAsks, 1);
    });

    test('signing out removes the phone, deletes the token and clears notifications', () async {
      await push.signOut();
      expect(api.unregistered, ['fcm-1']);
      expect(platform.deletes, 1);
      expect(notifier.cancelAlls, 1);
    });

    test('signing out offline still deletes the token, so pushes stop anyway', () async {
      api.serverDown = true;
      await push.signOut();
      expect(api.unregistered, isEmpty);
      expect(platform.deletes, 1);
    });
  });
}
