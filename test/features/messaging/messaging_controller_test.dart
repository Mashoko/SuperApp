import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvvm_sip_demo/features/messaging/data/messaging_api.dart';
import 'package:mvvm_sip_demo/features/messaging/data/messaging_cache.dart';
import 'package:mvvm_sip_demo/features/messaging/data/messaging_models.dart';
import 'package:mvvm_sip_demo/features/messaging/data/messaging_socket.dart';
import 'package:mvvm_sip_demo/features/messaging/presentation/messaging_controller.dart';
import 'package:mvvm_sip_demo/features/messaging/presentation/widgets/messaging_widgets.dart';
import 'package:mvvm_sip_demo/features/messaging/presentation/views/conversation_view.dart';
import 'package:mvvm_sip_demo/features/messaging/presentation/views/new_chat_view.dart';
import 'package:mvvm_sip_demo/features/messaging/presentation/views/privacy_view.dart';
import 'package:mvvm_sip_demo/features/messaging/presentation/widgets/report_sheet.dart';
import 'package:mvvm_sip_demo/features/messaging/push/push_setup.dart';

const me = 'aaaaaaaaaaaaaaaaaaaaaaaa';
const peer = 'bbbbbbbbbbbbbbbbbbbbbbbb';
const convId = 'cccccccccccccccccccccccc';

String tokenFor(String sub) {
  String part(Object o) => base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
  return '${part({'alg': 'HS256'})}.${part({'sub': sub, 'aud': 'app'})}.sig';
}

class FakeSocket implements MessagingSocket {
  @override
  final status = ValueNotifier<SocketStatus>(SocketStatus.offline);
  final _events = StreamController<Map<String, dynamic>>.broadcast();
  final sent = <Map<String, dynamic>>[];

  @override
  Stream<Map<String, dynamic>> get events => _events.stream;
  @override
  bool get isOnline => status.value == SocketStatus.online;
  @override
  Uri get url => Uri.parse('ws://test');

  void goOnline() => status.value = SocketStatus.online;
  void goOffline() => status.value = SocketStatus.offline;
  Future<void> emit(Map<String, dynamic> ev) async {
    _events.add(ev);
    await Future<void>.delayed(Duration.zero);
  }

  @override
  bool send(Map<String, dynamic> event) {
    if (!isOnline) return false;
    sent.add(event);
    return true;
  }

  @override
  void start() {}
  @override
  void stop() {}
  @override
  void reconnectNow() {}
  @override
  void dispose() {}
}

class FakeApi implements MessagingApi {
  List<ChatConversation> convs = [];
  final Map<String, List<ChatMessage>> server = {};
  final sentRest = <ChatMessage>[];
  final receipts = <(String, int)>[];
  Object? sendError;

  @override
  Future<List<ChatConversation>> conversations() async => convs;

  /// The server's change counter for convId.
  int rev = 0;
  int changeCalls = 0;
  Object? reactError;

  /// Replaces a stored message, as an edit, delete or reaction would.
  ChatMessage change(int seq, Map<String, dynamic> fields) {
    final list = server[convId]!;
    final i = list.indexWhere((m) => m.seq == seq);
    rev++;
    final updated = ChatMessage.fromJson({...list[i].toJson(), ...fields, 'rev': rev});
    list[i] = updated;
    return updated;
  }

  @override
  Future<({List<ChatMessage> messages, bool hasMore, int rev})> changes(String conversationId, int since) async {
    changeCalls++;
    final list = (server[conversationId] ?? const <ChatMessage>[]).where((m) => m.rev > since).toList()
      ..sort((a, b) => a.rev.compareTo(b.rev));
    return (messages: list, hasMore: false, rev: rev);
  }

  @override
  Future<ChatMessage> react(String conversationId, int seq, String? emoji) async {
    if (reactError != null) throw reactError!;
    return change(seq, {
      'reactions': [if (emoji != null) {'userId': me, 'emoji': emoji}],
    });
  }

  @override
  Future<ChatConversation> settings(String conversationId,
      {bool? pinned, bool? archived, bool mute = false, String? mutedUntil}) async {
    final c = convs.firstWhere((c) => c.id == conversationId);
    final updated = ChatConversation.fromJson({
      ...c.toJson(),
      if (pinned != null) 'pinnedAt': pinned ? DateTime.now().toUtc().toIso8601String() : null,
      if (archived != null) 'archived': archived,
      if (mute) 'mutedUntil': mutedUntil == 'always' ? '9999-12-31T00:00:00Z' : mutedUntil,
    });
    convs = [for (final x in convs) x.id == conversationId ? updated : x];
    return updated;
  }

  @override
  Future<({List<ChatMessage> messages, bool hasMore, int rev})> messages(String conversationId,
      {int? before, int? after, int limit = 50}) async {
    var list = List.of(server[conversationId] ?? const <ChatMessage>[]);
    if (after != null) {
      list = list.where((m) => m.seq! > after).take(limit).toList();
    } else {
      if (before != null) list = list.where((m) => m.seq! < before).toList();
      if (list.length > limit) list = list.sublist(list.length - limit);
    }
    return (messages: list, hasMore: list.length == limit, rev: rev);
  }

  @override
  Future<ChatMessage> send(ChatMessage m) async {
    if (sendError != null) throw sendError!;
    sentRest.add(m);
    final list = server.putIfAbsent(m.conversationId, () => []);
    final stored = msg(list.length + 1, m.senderId, m.text, clientId: m.clientId);
    list.add(stored);
    return stored;
  }

  @override
  Future<void> receipt(String conversationId, String kind, int seq) async => receipts.add((kind, seq));

  // ---- files
  final uploads = <(String kind, String name)>[];
  Object? uploadError;
  Completer<void>? uploadGate;
  int urlRequests = 0;
  final downloads = <String>[];

  @override
  Future<ChatAttachment> upload(String conversationId, String kind, File file,
      {String? fileName, void Function(double progress)? onProgress}) async {
    onProgress?.call(0.5);
    if (uploadGate != null) await uploadGate!.future;
    if (uploadError != null) throw uploadError!;
    uploads.add((kind, fileName ?? ''));
    return ChatAttachment(
      id: 'att${uploads.length}aaaaaaaaaaaaaaaaaaa',
      kind: kind,
      mime: kind == 'image' ? 'image/jpeg' : 'application/pdf',
      size: await file.length(),
      name: kind == 'file' ? fileName : null,
      url: '/api/messaging/files/x?exp=1&sig=s',
      urlExpiresAt: DateTime.now().add(const Duration(hours: 1)),
    );
  }

  @override
  Future<ChatAttachment> attachmentUrl(String attachmentId) async {
    urlRequests++;
    return ChatAttachment(
      id: attachmentId,
      kind: 'file',
      mime: 'application/pdf',
      size: 4,
      url: '/fresh/$attachmentId',
      urlExpiresAt: DateTime.now().add(const Duration(hours: 1)),
    );
  }

  @override
  Future<void> download(String path, File dest, {void Function(double progress)? onProgress}) async {
    downloads.add(path);
    await dest.parent.create(recursive: true);
    await dest.writeAsString('file-bytes');
  }

  String? renamedTo;

  ChatPrivacy privacyState = const ChatPrivacy();
  final privacyCalls = <Map<String, Object?>>[];

  @override
  Future<ChatPrivacy> privacy() async => privacyState;

  final reportCalls = <Map<String, Object?>>[];
  MessagingApiException? reportError;

  @override
  Future<void> report({
    required String kind,
    required String conversationId,
    required String reason,
    int? seq,
    String? userId,
    String? note,
  }) async {
    if (reportError != null) throw reportError!;
    reportCalls.add({'kind': kind, 'conversationId': conversationId, 'reason': reason, 'seq': seq, 'userId': userId, 'note': note});
  }

  @override
  Future<ChatPrivacy> updatePrivacy({String? lastSeen, bool? readReceipts, String? groupAdd}) async {
    privacyCalls.add({'lastSeen': lastSeen, 'readReceipts': readReceipts, 'groupAdd': groupAdd});
    privacyState = ChatPrivacy(
      lastSeen: lastSeen ?? privacyState.lastSeen,
      readReceipts: readReceipts ?? privacyState.readReceipts,
      groupAdd: groupAdd ?? privacyState.groupAdd,
      blocked: privacyState.blocked,
    );
    return privacyState;
  }

  @override
  Future<ChatPrivacy> setBlocked(String userId, bool blocked) async {
    privacyCalls.add({'block': userId, 'blocked': blocked});
    final others = privacyState.blocked.where((u) => u.id != userId).toList();
    privacyState = ChatPrivacy(
      lastSeen: privacyState.lastSeen,
      readReceipts: privacyState.readReceipts,
      groupAdd: privacyState.groupAdd,
      blocked: blocked ? [...others, ChatUser(id: userId, phone: '+263770000002', displayName: 'Tendai')] : others,
    );
    return privacyState;
  }

  @override
  Future<ChatConversation> renameGroup(String conversationId, String title) async {
    renamedTo = title;
    final c = convs.firstWhere((x) => x.id == conversationId);
    return ChatConversation.fromJson({...c.toJson(), 'title': title});
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SlowListApi extends FakeApi {
  Completer<void>? gate;
  @override
  Future<List<ChatConversation>> conversations() async {
    final snapshot = List.of(convs);
    if (gate != null) await gate!.future;
    return snapshot;
  }
}

ChatMessage msg(int seq, String sender, String text, {String? clientId}) => ChatMessage(
      id: 'id$seq',
      conversationId: convId,
      seq: seq,
      senderId: sender,
      clientId: clientId ?? 'client-$seq-xxxxxxxx',
      text: text,
      createdAt: DateTime(2026, 12, 17, 10, seq),
    );

ChatConversation conv({int lastSeq = 0, int unread = 0, int readSeq = 0}) => ChatConversation(
      id: convId,
      peer: const ChatUser(id: peer, phone: '+263770000002', displayName: 'Tendai'),
      lastSeq: lastSeq,
      lastMessage: null,
      unread: unread,
      readSeq: readSeq,
      peerDeliveredSeq: 0,
      peerReadSeq: 0,
      lastActivityAt: DateTime(2026, 12, 17),
    );

Future<void> settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late FakeApi api;
  late FakeSocket socket;
  late MessagingController ctrl;

  MessagingController build({String user = me}) => MessagingController(
        api: api,
        socket: socket,
        cache: MessagingCache(root: () async => tmp),
        token: () async => tokenFor(user),
      );

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('messaging-test-');
    api = FakeApi()..convs = [conv()];
    socket = FakeSocket();
    ctrl = build();
  });

  tearDown(() async {
    await ctrl.stop();
    await tmp.delete(recursive: true);
  });

  test('reads my user id from the token and loads conversations', () async {
    await ctrl.start();
    await settle();
    expect(ctrl.myId, me);
    expect(ctrl.conversations.single.title, 'Tendai');
  });

  test('a message sent offline stays pending, then goes over the socket on reconnect and is replaced by the ack', () async {
    api.sendError = const SocketException('offline'); // REST fallback also fails
    await ctrl.start();
    await ctrl.openConversation(convId);
    ctrl.sendText(convId, 'hello');
    await settle();
    final pending = ctrl.messagesFor(convId).single;
    expect(pending.isPending, isTrue);
    expect(deliveryStateOf(pending, ctrl.conversation(convId)), DeliveryState.pending);

    socket.goOnline();
    await settle();
    final sent = socket.sent.where((e) => e['type'] == 'send').toList();
    expect(sent, hasLength(1));
    expect(sent.single['clientId'], pending.clientId);

    await socket.emit({
      'type': 'ack',
      'clientId': pending.clientId,
      'message': msg(1, me, 'hello', clientId: pending.clientId).toJson(),
    });
    final list = ctrl.messagesFor(convId);
    expect(list, hasLength(1), reason: 'the ack replaces the pending copy, no duplicate');
    expect(list.single.seq, 1);
    expect(ctrl.conversation(convId)!.unread, 0, reason: 'own messages are never unread');
  });

  group('the chat on screen', () {
    const otherId = 'eeeeeeeeeeeeeeeeeeeeeeee';
    ChatConversation other() => ChatConversation.fromJson({...conv().toJson(), 'id': otherId});

    test('coming back to the app with a chat open clears its notification and marks it read', () async {
      final shown = <String?>[];
      ctrl.onActiveConversationChanged = shown.add;
      await ctrl.start();
      await ctrl.openConversation(convId);
      ctrl.didChangeAppLifecycleState(AppLifecycleState.paused);
      shown.clear();

      // A message arrives while the app is away; the push shows a notification.
      api.server[convId] = [msg(1, peer, 'While you were out')];
      api.convs = [conv(lastSeq: 1, unread: 1)];
      ctrl.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await settle();

      expect(shown, [convId]);
      expect(ctrl.conversation(convId)!.unread, 0);
      expect(api.receipts, contains(('read', 1)));
    });

    test('a refresh while the app is away does not mark the open chat read', () async {
      await ctrl.start();
      await ctrl.openConversation(convId);
      ctrl.didChangeAppLifecycleState(AppLifecycleState.paused);
      api.convs = [conv(lastSeq: 1, unread: 1)];
      socket.goOnline();
      await settle();
      expect(ctrl.conversation(convId)!.unread, 1);
    });

    test('closing a chat opened on top of another makes the one underneath active again', () async {
      api.convs = [conv(), other()];
      final shown = <String?>[];
      ctrl.onActiveConversationChanged = shown.add;
      await ctrl.start();
      await settle();
      await ctrl.openConversation(convId);
      await ctrl.openConversation(otherId);
      await socket.emit({'type': 'message', 'message': msg(1, peer, 'Under the other chat').toJson()});
      expect(ctrl.conversation(convId)!.unread, 1);

      ctrl.closeConversation(otherId);
      await settle();
      expect(shown, [convId, otherId, convId]);
      expect(ctrl.conversation(convId)!.unread, 0, reason: 'it is on screen again');
      await socket.emit({'type': 'message', 'message': msg(2, peer, 'Now visible').toJson()});
      expect(ctrl.conversation(convId)!.unread, 0);
    });

    test('closing both chats at once does not mark the one underneath read', () async {
      api.convs = [conv(), other()];
      await ctrl.start();
      await settle();
      await ctrl.openConversation(convId);
      await ctrl.openConversation(otherId);
      await socket.emit({'type': 'message', 'message': msg(1, peer, 'Not seen').toJson()});
      ctrl.closeConversation(otherId);
      ctrl.closeConversation(convId);
      await settle();
      expect(ctrl.activeConversationId, isNull);
      expect(ctrl.conversation(convId)!.unread, 1);
    });

    testWidgets('tapping the notification of the chat on screen does not open it twice', (tester) async {
      await tester.runAsync(() async {
        await ctrl.start();
        await settle();
      });
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(navigatorKey: nav, home: const Scaffold(body: Text('Home'))));
      Future<void> tapNotification() async {
        await tester.runAsync(() async {
          unawaited(openChatFromNotification(ctrl, nav, convId));
          await settle();
        });
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.runAsync(settle);
      }

      await tapNotification();
      expect(find.byType(ConversationView), findsOneWidget);
      await tapNotification();
      expect(find.byType(ConversationView, skipOffstage: false), findsOneWidget);
      nav.currentState!.pop();
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.text('Home'), findsOneWidget);
    });
  });

  test('with the socket down, sending falls back to REST', () async {
    await ctrl.start();
    await ctrl.openConversation(convId);
    ctrl.sendText(convId, 'via rest');
    await settle();
    expect(api.sentRest.single.text, 'via rest');
    expect(ctrl.messagesFor(convId).single.seq, 1);
  });

  test('a permanent refusal marks the message failed; retry re-queues it', () async {
    api.sendError = MessagingApiException(400, 'Messages can be at most 4096 characters.', 'TOO_LONG');
    await ctrl.start();
    await ctrl.openConversation(convId);
    ctrl.sendText(convId, 'x');
    await settle();
    final failed = ctrl.messagesFor(convId).single;
    expect(failed.failed, isTrue);
    expect(failed.error, contains('4096'));

    api.sendError = null;
    ctrl.retry(failed.clientId);
    await settle();
    expect(ctrl.messagesFor(convId).single.seq, 1);
  });

  test('pending messages survive a restart (outbox is persisted)', () async {
    api.sendError = const SocketException('offline');
    await ctrl.start();
    await ctrl.openConversation(convId);
    ctrl.sendText(convId, 'keep me');
    await ctrl.stop(); // flushes the cache

    final again = build();
    await again.start();
    await settle();
    final kept = again.messagesFor(convId).single;
    expect(kept.text, 'keep me');
    expect(kept.isPending, isTrue);
    await again.stop();
  });

  test('an incoming message counts as unread and is acknowledged as delivered', () async {
    await ctrl.start();
    await settle();
    socket.goOnline();
    await settle();
    socket.sent.clear();
    await socket.emit({'type': 'message', 'message': msg(1, peer, 'hi').toJson()});
    expect(ctrl.conversation(convId)!.unread, 1);
    expect(ctrl.conversation(convId)!.lastMessage!.preview, 'hi');
    final receipt = socket.sent.singleWhere((e) => e['type'] == 'receipt');
    expect(receipt, containsPair('kind', 'delivered'));
    expect(receipt, containsPair('seq', 1));
  });

  test('a conversation list that was fetched before a live message never overwrites it', () async {
    final slow = _SlowListApi()..convs = [conv()];
    api = slow;
    ctrl = build();
    await ctrl.start();
    await settle(); // the chat is known locally, as it is from the cache in the app

    final gate = Completer<void>();
    slow.gate = gate;
    final refresh = ctrl.refreshConversations(); // snapshot taken now: no messages
    await settle();
    await socket.emit({'type': 'message', 'message': msg(1, peer, 'one').toJson()});
    await socket.emit({'type': 'message', 'message': msg(2, peer, 'two').toJson()});
    gate.complete(); // the stale snapshot lands after both messages
    await refresh;
    expect(ctrl.conversation(convId)!.unread, 2);
    expect(ctrl.conversation(convId)!.lastMessage!.preview, 'two');
  });

  test('a message in the open chat is marked read, not unread', () async {
    await ctrl.start();
    await ctrl.openConversation(convId);
    socket.goOnline();
    await settle();
    socket.sent.clear();
    await socket.emit({'type': 'message', 'message': msg(1, peer, 'seen').toJson()});
    expect(ctrl.conversation(convId)!.unread, 0);
    expect(socket.sent.singleWhere((e) => e['type'] == 'receipt')['kind'], 'read');
  });

  test('a duplicate event does not duplicate the message', () async {
    await ctrl.start();
    await ctrl.openConversation(convId);
    final m = msg(1, peer, 'once').toJson();
    await socket.emit({'type': 'message', 'message': m});
    await socket.emit({'type': 'message', 'message': m});
    expect(ctrl.messagesFor(convId), hasLength(1));
  });

  test('a gap in seqs triggers a sync that fills it in order', () async {
    api.server[convId] = [msg(1, peer, 'one'), msg(2, peer, 'two'), msg(3, peer, 'three')];
    api.convs = [conv(lastSeq: 1)];
    await ctrl.start();
    await settle();
    // Open with only seq 1 on the server view.
    api.server[convId] = [msg(1, peer, 'one')];
    await ctrl.openConversation(convId);
    api.server[convId] = [msg(1, peer, 'one'), msg(2, peer, 'two'), msg(3, peer, 'three')];
    await socket.emit({'type': 'message', 'message': msg(3, peer, 'three').toJson()});
    await settle();
    expect(ctrl.messagesFor(convId).map((m) => m.seq), [1, 2, 3]);
  });

  test('receipts from the peer move delivery state forward', () async {
    await ctrl.start();
    await ctrl.openConversation(convId);
    await socket.emit({'type': 'ack', 'message': msg(1, me, 'mine').toJson()});
    final m = ctrl.messagesFor(convId).single;
    expect(deliveryStateOf(m, ctrl.conversation(convId)), DeliveryState.sent);
    await socket.emit({'type': 'receipt', 'conversationId': convId, 'userId': peer, 'deliveredSeq': 1, 'readSeq': 0});
    expect(deliveryStateOf(m, ctrl.conversation(convId)), DeliveryState.delivered);
    await socket.emit({'type': 'receipt', 'conversationId': convId, 'userId': peer, 'deliveredSeq': 1, 'readSeq': 1});
    expect(deliveryStateOf(m, ctrl.conversation(convId)), DeliveryState.read);
    // An older receipt arriving late never moves it back.
    await socket.emit({'type': 'receipt', 'conversationId': convId, 'userId': peer, 'deliveredSeq': 0, 'readSeq': 0});
    expect(deliveryStateOf(m, ctrl.conversation(convId)), DeliveryState.read);
  });

  test('typing shows, then expires on its own after the ttl', () async {
    await ctrl.start();
    await socket.emit({'type': 'typing', 'conversationId': convId, 'userId': peer, 'typing': true, 'ttlMs': 80});
    expect(ctrl.isTyping(convId), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(ctrl.isTyping(convId), isFalse);
  });

  test('presence updates the peer', () async {
    await ctrl.start();
    await settle();
    await socket.emit({'type': 'presence', 'userId': peer, 'online': true});
    expect(ctrl.conversation(convId)!.peer!.online, isTrue);
    await socket.emit({'type': 'presence', 'userId': peer, 'online': false, 'lastSeenAt': '2026-12-17T08:00:00Z'});
    expect(ctrl.conversation(convId)!.peer!.online, isFalse);
    expect(ctrl.conversation(convId)!.peer!.lastSeenAt, isNotNull);
  });

  test('losing the connection clears online and typing, since neither is known offline', () async {
    await ctrl.start();
    await settle();
    socket.goOnline();
    await socket.emit({'type': 'presence', 'userId': peer, 'online': true});
    await socket.emit({'type': 'typing', 'conversationId': convId, 'userId': peer, 'typing': true});
    socket.goOffline();
    await settle();
    expect(ctrl.conversation(convId)!.peer!.online, isFalse);
    expect(ctrl.isTyping(convId), isFalse);
  });

  group('files', () {
    late File picked;
    setUp(() async {
      picked = File('${tmp.path}/picked.pdf')..writeAsStringSync('%PDF-1.4 test');
    });

    test('a file is uploaded first, then sent over the socket with its type and attachment id', () async {
      await ctrl.start();
      await ctrl.openConversation(convId);
      socket.goOnline();
      await settle();
      await ctrl.sendFile(convId, 'file', picked, name: 'report.pdf', caption: 'Q4');
      await settle();
      expect(api.uploads.single, ('file', 'report.pdf'));
      final send = socket.sent.singleWhere((e) => e['type'] == 'send');
      expect(send['messageType'], 'file');
      expect(send['attachmentId'], startsWith('att1'));
      expect(send['text'], 'Q4');

      // Ack: the outbox copy becomes the cached copy of the attachment.
      final pending = ctrl.messagesFor(convId).single;
      final stored = ChatMessage(
        id: 'm1',
        conversationId: convId,
        seq: 1,
        senderId: me,
        clientId: pending.clientId,
        text: 'Q4',
        createdAt: DateTime.now(),
        type: 'file',
        attachment: pending.attachment,
      );
      await socket.emit({'type': 'ack', 'message': stored.toJson()});
      await settle();
      expect(ctrl.messagesFor(convId).single.seq, 1);
      expect(await ctrl.cachedFileFor(pending.attachment!), isNotNull);
      expect(ctrl.conversation(convId)!.lastMessage!.preview, 'report.pdf: Q4');
    });

    test('the original can be deleted right after sending: the controller keeps its own copy', () async {
      api.uploadGate = Completer<void>();
      await ctrl.start();
      await ctrl.openConversation(convId);
      await ctrl.sendFile(convId, 'file', picked, name: 'report.pdf');
      await picked.delete();
      api.uploadGate!.complete();
      await settle();
      expect(api.uploads, hasLength(1));
    });

    test('a refused upload marks the message failed; a network error keeps it pending', () async {
      await ctrl.start();
      await ctrl.openConversation(convId);
      api.uploadError = MessagingApiException(415, 'This type of file cannot be sent.', 'BAD_FILE');
      await ctrl.sendFile(convId, 'file', picked, name: 'a.pdf');
      await settle();
      expect(ctrl.messagesFor(convId).single.failed, isTrue);

      api.uploadError = const SocketException('offline');
      await ctrl.sendFile(convId, 'file', picked, name: 'b.pdf');
      await settle();
      final second = ctrl.messagesFor(convId).last;
      expect(second.isPending, isTrue);
      expect(second.failed, isFalse);
    });

    test('an uploaded file is not uploaded again after a restart', () async {
      await ctrl.start();
      await ctrl.openConversation(convId); // socket offline, REST send fails
      api.sendError = const SocketException('offline');
      await ctrl.sendFile(convId, 'file', picked, name: 'once.pdf');
      await settle();
      expect(api.uploads, hasLength(1));
      await ctrl.stop();

      api.sendError = null;
      final again = build();
      await again.start();
      await again.openConversation(convId);
      await settle();
      expect(api.uploads, hasLength(1), reason: 'the outbox kept the attachment id');
      expect(api.sentRest.single.attachment, isNotNull);
      await again.stop();
    });

    test('downloads use a fresh link when the stored one has expired, and only once', () async {
      await ctrl.start();
      final old = ChatAttachment(
        id: 'bbbbbbbbbbbbbbbbbbbbbbbb',
        kind: 'file',
        mime: 'application/pdf',
        size: 4,
        name: 'old.pdf',
        url: '/expired',
        urlExpiresAt: DateTime.now().subtract(const Duration(minutes: 5)),
      );
      final results = await Future.wait([ctrl.fileFor(old), ctrl.fileFor(old)]);
      expect(results[0].path, results[1].path);
      expect(api.urlRequests, 1);
      expect(api.downloads, ['/fresh/bbbbbbbbbbbbbbbbbbbbbbbb']);
      await ctrl.fileFor(old);
      expect(api.downloads, hasLength(1), reason: 'served from the cache the second time');
    });
  });

  test("another account on the same device never sees the first account's chats", () async {
    await ctrl.start();
    await ctrl.openConversation(convId);
    await socket.emit({'type': 'message', 'message': msg(1, peer, 'private to me').toJson()});
    await ctrl.stop();

    api.convs = [];
    final other = build(user: 'dddddddddddddddddddddddd');
    await other.start();
    await settle();
    expect(other.conversations, isEmpty);
    expect(other.messagesFor(convId), isEmpty);
    await other.stop();
  });

  group('edits, deletes and reactions', () {
    ChatConversation withRev(ChatConversation c, int rev) => ChatConversation.fromJson({...c.toJson(), 'lastRev': rev});

    Future<void> openWith(List<ChatMessage> messages) async {
      api.server[convId] = messages;
      final last = messages.last;
      api.convs = [
        ChatConversation.fromJson({
          ...withRev(conv(lastSeq: messages.length, readSeq: messages.length), api.rev).toJson(),
          'lastMessage': LastMessage(seq: last.seq!, senderId: last.senderId, preview: previewFor(last), at: last.createdAt).toJson(),
        }),
      ];
      await ctrl.start();
      await settle();
      await ctrl.openConversation(convId);
      await settle();
    }

    test('changes made while the app was closed are applied on the next start, from the cache too', () async {
      await openWith([msg(1, peer, 'see you at 3'), msg(2, peer, 'bring the invoice')]);
      await ctrl.stop();

      api.change(1, {'text': 'see you at 4', 'editedAt': DateTime.now().toUtc().toIso8601String()});
      api.change(2, {'deleted': true, 'text': null});
      api.convs = [withRev(api.convs.single, api.rev)];

      ctrl = build();
      await ctrl.start();
      await settle();
      await ctrl.openConversation(convId);
      await settle();
      final list = ctrl.messagesFor(convId);
      expect(list.map((m) => m.text), ['see you at 4', '']);
      expect(list.first.editedAt, isNotNull);
      expect(list.last.deleted, isTrue);
      expect(previewFor(list.last), deletedPreview);

      // Restart again, offline: the cache already holds the changed versions.
      await ctrl.stop();
      api.server[convId] = [];
      ctrl = build();
      await ctrl.start();
      await settle();
      await ctrl.openConversation(convId);
      expect(ctrl.messagesFor(convId).first.text, 'see you at 4');
    });

    test('a live update replaces the message and the chat preview', () async {
      await openWith([msg(1, peer, 'hello'), msg(2, peer, 'meet at 3')]);
      final edited = api.change(2, {'text': 'meet at 4'});
      await socket.emit({'type': 'update', 'message': edited.toJson()});
      expect(ctrl.messagesFor(convId).last.text, 'meet at 4');
      expect(ctrl.conversation(convId)!.lastMessage?.preview, 'meet at 4');
    });

    test('a message deleted for me disappears from every list, live or by sync', () async {
      await openWith([msg(1, peer, 'a'), msg(2, peer, 'b'), msg(3, peer, 'c')]);
      await socket.emit({
        'type': 'update',
        'message': {'id': 'id2', 'conversationId': convId, 'seq': 2, 'rev': api.rev + 1, 'hidden': true},
      });
      expect(ctrl.messagesFor(convId).map((m) => m.seq), [1, 3]);
      // A later page that includes the hidden stub does not bring it back.
      await ctrl.stop();
      api.server[convId] = [
        msg(1, peer, 'a'),
        ChatMessage.fromJson({'id': 'id2', 'conversationId': convId, 'seq': 2, 'hidden': true}),
        msg(3, peer, 'c'),
      ];
      ctrl = build();
      await ctrl.start();
      await settle();
      await ctrl.openConversation(convId);
      expect(ctrl.messagesFor(convId).map((m) => m.seq), [1, 3]);
    });

    test('a missed change is never skipped: only the next change number moves the counter on', () async {
      await openWith([msg(1, peer, 'one'), msg(2, peer, 'two')]);
      final callsBefore = api.changeCalls;
      final first = api.change(1, {'text': 'one!'});
      api.change(2, {'text': 'two!'}); // never arrives live
      final third = api.change(1, {'text': 'one!!'});
      await socket.emit({'type': 'update', 'message': first.toJson()});
      await socket.emit({'type': 'update', 'message': third.toJson()});
      expect(ctrl.messagesFor(convId).last.text, 'two', reason: 'the missed edit is not here yet');

      // The next refresh sees the server is ahead and fetches the changes.
      api.convs = [withRev(api.convs.single, api.rev)];
      await ctrl.refreshConversations();
      await settle();
      expect(api.changeCalls, greaterThan(callsBefore));
      expect(ctrl.messagesFor(convId).map((m) => m.text), ['one!!', 'two!']);
    });

    test('a live update for a chat that is not open does not move its counter past the cached copy', () async {
      await openWith([msg(1, peer, 'cached text')]);
      await ctrl.stop();
      ctrl = build();
      await ctrl.start();
      await settle();
      // Not opened this session: messages are only in the cache.
      final edited = api.change(1, {'text': 'edited while closed'});
      await socket.emit({'type': 'update', 'message': edited.toJson()});
      api.server[convId] = [edited];
      await ctrl.openConversation(convId);
      await settle();
      expect(ctrl.messagesFor(convId).single.text, 'edited while closed');
    });

    test('a reaction shows at once and is taken back if the server refuses it', () async {
      await openWith([msg(1, peer, 'good news')]);
      await ctrl.react(convId, 1, '👍');
      expect(ctrl.messagesFor(convId).single.reactionOf(me), '👍');
      api.reactError = MessagingApiException(400, 'This message was deleted.', 'DELETED');
      await expectLater(ctrl.react(convId, 1, '❤️'), throwsA(isA<MessagingApiException>()));
      expect(ctrl.messagesFor(convId).single.reactionOf(me), '👍');
    });

    test('pinned chats sort first; muted and archived chats do not count as unread', () async {
      const other = 'dddddddddddddddddddddddd';
      api.convs = [
        conv(lastSeq: 3, unread: 3),
        ChatConversation.fromJson({
          ...conv(lastSeq: 2, unread: 2).toJson(),
          'id': other,
          'lastActivityAt': DateTime(2026, 12, 18).toUtc().toIso8601String(),
        }),
      ];
      await ctrl.start();
      await settle();
      expect(ctrl.conversations.first.id, other, reason: 'newest activity first');
      expect(ctrl.totalUnread, 5);
      await ctrl.setPinned(convId, true);
      expect(ctrl.conversations.first.id, convId);
      await ctrl.setMuted(other, forever: true);
      expect(ctrl.conversation(other)!.mutedForever, isTrue);
      expect(ctrl.totalUnread, 3);
      await ctrl.setArchived(convId, true);
      expect(ctrl.totalUnread, 0);
      expect(ctrl.archivedCount, 1);
    });

    test('a photo deleted for everyone is also removed from this phone', () async {
      final photo = ChatMessage.fromJson({
        ...msg(1, peer, '').toJson(),
        'type': 'image',
        'attachment': {'id': 'photo1aaaaaaaaaaaaaaaaaa', 'kind': 'image', 'mime': 'image/jpeg', 'size': 4},
      });
      await openWith([photo]);
      final file = await ctrl.fileFor(photo.attachment!);
      expect(await file.exists(), isTrue);
      final deleted = api.change(1, {'deleted': true, 'attachment': null, 'type': 'image'});
      await socket.emit({'type': 'update', 'message': deleted.toJson()});
      await settle();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(await file.exists(), isFalse);
      expect(ctrl.messagesFor(convId).single.hasMedia, isFalse);
    });

    test('search finds text in cached chats that were never opened this session', () async {
      await openWith([msg(1, peer, 'Invoice for December'), msg(2, peer, 'thanks')]);
      await ctrl.stop();
      ctrl = build();
      await ctrl.start();
      await settle();
      final found = await ctrl.searchLocal('invoice');
      expect(found.map((m) => m.text), ['Invoice for December']);
      expect(await ctrl.searchLocal('i'), isEmpty);
    });

    test('sending into an unread, archived chat marks it read and brings it back', () async {
      api.convs = [ChatConversation.fromJson({...conv(lastSeq: 2, unread: 2).toJson(), 'archived': true})];
      await ctrl.start();
      await settle();
      expect(ctrl.archivedCount, 1);
      // A forwarded message lands here without the chat being opened.
      await socket.emit({'type': 'message', 'message': msg(3, me, 'forwarded').toJson()});
      final c = ctrl.conversation(convId)!;
      expect(c.unread, 0);
      expect(c.readSeq, 3);
      expect(c.archived, isFalse);
    });
  });

  group('chat screen gestures (touch)', () {
    Future<void> frames(WidgetTester tester) async {
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> pumpChat(WidgetTester tester) async {
      api.server[convId] = [msg(1, peer, 'Can you send the December invoice before Friday?')];
      api.convs = [conv(lastSeq: 1, readSeq: 1)];
      socket.goOnline();
      await tester.runAsync(() async {
        await ctrl.start();
        await settle();
        await ctrl.openConversation(convId);
      });
      await tester.pumpWidget(MaterialApp(home: ConversationView(conversationId: convId, controller: ctrl)));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await frames(tester);
    }

    testWidgets('a finger swipe right on a message starts a reply; a short one does not', (tester) async {
      await pumpChat(tester);
      final text = find.text('Can you send the December invoice before Friday?');
      expect(text, findsOneWidget);
      await tester.drag(text, const Offset(30, 0));
      await frames(tester);
      expect(find.text('Replying to Tendai'), findsNothing);
      await tester.drag(text, const Offset(90, 0));
      await frames(tester);
      expect(find.text('Replying to Tendai'), findsOneWidget);
    });

    testWidgets('a long press on a text message opens its actions', (tester) async {
      await pumpChat(tester);
      await tester.longPress(find.text('Can you send the December invoice before Friday?'));
      await frames(tester);
      expect(find.text('Forward'), findsOneWidget);
      expect(find.text('Copy text'), findsOneWidget);
      expect(find.text('Edit'), findsNothing, reason: 'not my message');
    });

    testWidgets('choosing Edit puts the text in the composer, focused once the sheet has closed', (tester) async {
      api.server[convId] = [msg(1, me, 'Invoice sent to your emial')];
      api.convs = [conv(lastSeq: 1, readSeq: 1)];
      // Recent, so it can still be edited.
      api.server[convId] = [
        ChatMessage.fromJson({...api.server[convId]!.single.toJson(), 'createdAt': DateTime.now().toUtc().toIso8601String()}),
      ];
      socket.goOnline();
      await tester.runAsync(() async {
        await ctrl.start();
        await settle();
        await ctrl.openConversation(convId);
      });
      await tester.pumpWidget(MaterialApp(home: ConversationView(conversationId: convId, controller: ctrl)));
      await frames(tester);
      await tester.longPress(find.text('Invoice sent to your emial'));
      await frames(tester);
      await tester.tap(find.text('Edit'));
      await frames(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Editing message'), findsOneWidget);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, 'Invoice sent to your emial');
      expect(field.focusNode!.hasFocus, isTrue);
    });
  });

  group('groups', () {
    const third = 'eeeeeeeeeeeeeeeeeeeeeeee';
    ChatConversation groupConv({int lastSeq = 1}) => ChatConversation.fromJson({
          'id': convId,
          'type': 'group',
          'title': 'Team',
          'myRole': 'admin',
          'members': [
            {'id': me, 'phone': '+263770000001', 'role': 'admin', 'deliveredSeq': lastSeq, 'readSeq': lastSeq},
            {'id': peer, 'phone': '+263770000002', 'displayName': 'Tendai', 'deliveredSeq': 0, 'readSeq': 0},
            {'id': third, 'phone': '+263770000003', 'displayName': 'Rudo', 'deliveredSeq': 0, 'readSeq': 0},
          ],
          'lastSeq': lastSeq,
          'readSeq': lastSeq,
          'lastActivityAt': DateTime(2026, 12, 17).toUtc().toIso8601String(),
        });

    test('ticks turn read only when every other member has read', () async {
      api.convs = [groupConv()];
      await ctrl.start();
      await settle();
      final m = msg(1, me, 'hello team');
      expect(deliveryStateOf(m, ctrl.conversation(convId)), DeliveryState.sent);
      await socket.emit({'type': 'receipt', 'conversationId': convId, 'userId': peer, 'deliveredSeq': 1, 'readSeq': 1});
      expect(deliveryStateOf(m, ctrl.conversation(convId)), DeliveryState.sent, reason: 'Rudo has not got it yet');
      await socket.emit({'type': 'receipt', 'conversationId': convId, 'userId': third, 'deliveredSeq': 1, 'readSeq': 0});
      expect(deliveryStateOf(m, ctrl.conversation(convId)), DeliveryState.delivered);
      await socket.emit({'type': 'receipt', 'conversationId': convId, 'userId': third, 'deliveredSeq': 1, 'readSeq': 1});
      expect(deliveryStateOf(m, ctrl.conversation(convId)), DeliveryState.read);
      expect(ctrl.conversation(convId)!.member(peer)!.readSeq, 1);
    });

    test('typing names who is typing; group events read with names', () async {
      api.convs = [groupConv()];
      await ctrl.start();
      await settle();
      await socket.emit({'type': 'typing', 'conversationId': convId, 'userId': peer, 'typing': true, 'ttlMs': 6000});
      expect(ctrl.typingLine(convId), 'Tendai is typing…');
      await socket.emit({'type': 'typing', 'conversationId': convId, 'userId': third, 'typing': true, 'ttlMs': 6000});
      expect(ctrl.typingLine(convId), '2 people are typing…');
      final event = ChatMessage.fromJson({
        ...msg(2, me, '').toJson(),
        'type': 'system',
        'system': {'action': 'added', 'actorId': me, 'targetIds': [third]},
      });
      await socket.emit({'type': 'message', 'message': event.toJson()});
      expect(ctrl.conversation(convId)!.lastMessage!.preview, 'You added Rudo');
      expect(event.hasMedia, isFalse);
    });

    test('a removed member keeps the messages on this phone, read-only, until they delete the chat', () async {
      api.convs = [groupConv(lastSeq: 2)];
      api.server[convId] = [msg(1, peer, 'plan for Friday'), msg(2, third, 'agreed')];
      await ctrl.start();
      await settle();
      await ctrl.openConversation(convId);
      await socket.emit({'type': 'removed', 'conversationId': convId});
      expect(ctrl.conversation(convId)!.left, isTrue);
      expect(ctrl.messagesFor(convId), hasLength(2));

      // The server no longer lists it; a refresh keeps it here.
      api.convs = [];
      await ctrl.refreshConversations();
      expect(ctrl.conversation(convId)?.left, isTrue);

      // After a restart too.
      await ctrl.stop();
      ctrl = build();
      await ctrl.start();
      await settle();
      expect(ctrl.conversation(convId)?.left, isTrue);
      await ctrl.openConversation(convId);
      expect(ctrl.messagesFor(convId).map((m) => m.text), ['plan for Friday', 'agreed']);

      await ctrl.deleteLeftChat(convId);
      expect(ctrl.conversation(convId), isNull);
      expect(ctrl.messagesFor(convId), isEmpty);
    });

    Future<void> pumpGroup(WidgetTester tester) async {
      api.convs = [groupConv(lastSeq: 5)];
      api.server[convId] = [
        msg(1, peer, 'Morning all'),
        msg(2, peer, 'Stock count at 10'),
        ChatMessage.fromJson({
          ...msg(3, me, '').toJson(),
          'type': 'system',
          'system': {'action': 'added', 'actorId': me, 'targetIds': [third]},
        }),
        msg(4, third, 'Thanks for adding me'),
        msg(5, me, 'Welcome Rudo'),
      ];
      socket.goOnline();
      await tester.runAsync(() async {
        await ctrl.start();
        await settle();
        await ctrl.openConversation(convId);
        await socket.emit({'type': 'receipt', 'conversationId': convId, 'userId': peer, 'deliveredSeq': 5, 'readSeq': 5});
        await socket.emit({'type': 'receipt', 'conversationId': convId, 'userId': third, 'deliveredSeq': 5, 'readSeq': 0});
      });
      await tester.pumpWidget(MaterialApp(home: ConversationView(conversationId: convId, controller: ctrl)));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets('a group chat shows members, sender names once per run, and events as lines', (tester) async {
      await pumpGroup(tester);
      expect(find.text('Team'), findsOneWidget);
      expect(find.text('You, Rudo, Tendai'), findsOneWidget);
      expect(find.byTooltip('Voice call'), findsNothing, reason: 'no group calls');
      expect(find.text('Tendai'), findsOneWidget, reason: 'two messages in a row, one name');
      expect(find.text('Rudo'), findsOneWidget);
      expect(find.text('You added Rudo'), findsOneWidget);
    });

    testWidgets('Info on my message lists who read it and who only has it', (tester) async {
      await pumpGroup(tester);
      await tester.longPress(find.text('Welcome Rudo'));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.tap(find.text('Info'));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.text('Read by (1)'), findsOneWidget);
      expect(find.text('Delivered to (1)'), findsOneWidget);
      expect(find.text('Waiting (0)'), findsOneWidget);
      expect(find.text('Tendai'), findsNWidgets(2), reason: 'in the chat and under Read by');
    });

    testWidgets('after being removed the chat is read-only and offers to delete it', (tester) async {
      await pumpGroup(tester);
      await tester.runAsync(() => socket.emit({'type': 'removed', 'conversationId': convId}));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.text('You are no longer in this group'), findsOneWidget);
      expect(find.text('Delete chat'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Morning all'), findsOneWidget, reason: 'messages stay readable');
      await tester.longPress(find.text('Morning all'));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.text('Copy text'), findsOneWidget);
      expect(find.text('Reply'), findsNothing);
      expect(find.text('Forward'), findsNothing);
    });

    testWidgets('renaming from group info saves the name and closes the dialog cleanly', (tester) async {
      await pumpGroup(tester);
      await tester.tap(find.text('Team'));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.text('Group info'), findsOneWidget);
      await tester.tap(find.byTooltip('Rename group'));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.enterText(find.byType(TextField), 'December stock count');
      await tester.tap(find.text('Save'));
      // Run the dialog's close animation through; a disposed controller fails here.
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      expect(tester.takeException(), isNull);
      expect(api.renamedTo, 'December stock count');
    });

    test("a group event from the server's chat list is worded for this phone", () {
      final c = ChatConversation.fromJson({
        ...groupConv().toJson(),
        'lastMessage': {
          'seq': 2,
          'senderId': me,
          'type': 'system',
          'preview': '+263770000001 added +263770000003',
          'at': DateTime(2026, 12, 17).toUtc().toIso8601String(),
          'system': {'action': 'added', 'actorId': me, 'targetIds': [third]},
        },
      });
      expect(c.lastMessage!.textFor(c, me), 'You added Rudo');
      expect(c.lastMessage!.textFor(c, peer), '+263770000001 added Rudo', reason: 'no saved name, so the number');
      // Survives the cache round trip.
      final cached = ChatConversation.fromJson(c.toJson());
      expect(cached.lastMessage!.textFor(cached, me), 'You added Rudo');
    });

    testWidgets('adding members: typed numbers are added, people already in the group are refused', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: NewChatView(controller: ctrl, pickMany: true, title: 'Add members', excludePhones: const {'+263770000099'}),
      ));
      await tester.pump();
      await tester.enterText(find.byType(TextField), '0770000099');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(find.text('Already in this group.'), findsOneWidget);
      expect(find.byType(InputChip), findsNothing);

      await tester.enterText(find.byType(TextField), '0770000088');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(find.widgetWithText(InputChip, '+263770000088'), findsOneWidget);
      expect(find.text('Already in this group.'), findsNothing);
    });

    test('being added back makes the group active again', () async {
      api.convs = [groupConv()];
      await ctrl.start();
      await settle();
      await socket.emit({'type': 'removed', 'conversationId': convId});
      api.convs = [];
      await ctrl.refreshConversations();
      expect(ctrl.conversation(convId)!.left, isTrue);
      api.convs = [groupConv()];
      await ctrl.refreshConversations();
      expect(ctrl.conversation(convId)!.left, isFalse, reason: 'the server lists it again');
    });
  });

  group('privacy and blocking', () {
    test('blocking makes the chat read-only and hides their status at once; unblocking restores sending', () async {
      api.convs = [conv().copyWith(peer: ChatUser(id: peer, phone: '+263770000002', displayName: 'Tendai', online: true, lastSeenAt: DateTime(2026, 12, 17, 9)))];
      await ctrl.start();
      await settle();
      expect(ctrl.canAct(convId), isTrue);
      await ctrl.setBlocked(peer, true);
      final c = ctrl.conversation(convId)!;
      expect(c.blocked, isTrue);
      expect(c.peer!.online, isFalse);
      expect(c.peer!.lastSeenAt, isNull);
      expect(ctrl.canAct(convId), isFalse);
      expect(ctrl.privacy!.isBlocked(peer), isTrue);
      await ctrl.setBlocked(peer, false);
      expect(ctrl.conversation(convId)!.blocked, isFalse);
      expect(ctrl.canAct(convId), isTrue);
    });

    test('a presence event without last seen clears the one shown', () async {
      api.convs = [conv().copyWith(peer: ChatUser(id: peer, phone: '+263770000002', lastSeenAt: DateTime(2026, 12, 17, 9)))];
      await ctrl.start();
      await settle();
      await socket.emit({'type': 'presence', 'userId': peer, 'online': false, 'lastSeenAt': null});
      expect(ctrl.conversation(convId)!.peer!.lastSeenAt, isNull);
    });

    test('the blocked flag survives the cache', () {
      final c = ChatConversation.fromJson({...conv().toJson(), 'blocked': true});
      expect(ChatConversation.fromJson(c.toJson()).blocked, isTrue);
      expect(ChatConversation.fromJson(conv().toJson()).blocked, isFalse);
    });

    testWidgets('without a last-seen line the name sits level with the picture', (tester) async {
      api.convs = [conv(lastSeq: 1, readSeq: 1)];
      await tester.runAsync(() async {
        await ctrl.start();
        await settle();
      });
      await tester.pumpWidget(MaterialApp(home: ConversationView(conversationId: convId, controller: ctrl)));
      await tester.pump(const Duration(milliseconds: 50));
      final bar = find.byType(AppBar);
      final name = find.descendant(of: bar, matching: find.text('Tendai'));
      final picture = find.descendant(of: bar, matching: find.byType(ChatAvatar));
      expect(tester.getCenter(name).dy, closeTo(tester.getCenter(picture).dy, 1));
    });

    testWidgets('a chat with someone blocked offers Unblock instead of the composer', (tester) async {
      api.server[convId] = [msg(1, peer, 'Are you coming?')];
      api.convs = [ChatConversation.fromJson({...conv(lastSeq: 1, readSeq: 1).toJson(), 'blocked': true})];
      socket.goOnline();
      await tester.runAsync(() async {
        await ctrl.start();
        await settle();
        await ctrl.openConversation(convId);
      });
      await tester.pumpWidget(MaterialApp(home: ConversationView(conversationId: convId, controller: ctrl)));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.text('You blocked Tendai. Unblock them to send a message.'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.byTooltip('Voice call'), findsNothing);
      await tester.tap(find.text('Unblock'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(api.privacyCalls.last, {'block': peer, 'blocked': false});
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('Privacy shows the settings and saves a new last-seen choice', (tester) async {
      api.privacyState = const ChatPrivacy(readReceipts: false);
      await tester.runAsync(() async {
        await ctrl.start();
        await settle();
      });
      await tester.pumpWidget(MaterialApp(home: PrivacyView(controller: ctrl)));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
      expect(find.text('Everyone'), findsOneWidget);
      expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isFalse);
      await tester.tap(find.text('Last seen and online'));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.tap(find.text('Nobody'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(api.privacyCalls.last['lastSeen'], 'nobody');
      expect(find.text('Nobody'), findsOneWidget);
    });
  });

  group('reports', () {
    test('reporting a person with Also block sends the report, then blocks', () async {
      api.convs = [conv()];
      await ctrl.start();
      await settle();
      await ctrl.report(conversationId: convId, kind: 'person', reason: 'scam', userId: peer, note: 'asked for money', block: true);
      expect(api.reportCalls.single,
          {'kind': 'person', 'conversationId': convId, 'reason': 'scam', 'seq': null, 'userId': peer, 'note': 'asked for money'});
      expect(api.privacyCalls.last, {'block': peer, 'blocked': true});
    });

    test('a refused report does not block', () async {
      api.convs = [conv()];
      api.reportError = MessagingApiException(429, 'Too many');
      await ctrl.start();
      await settle();
      await expectLater(ctrl.report(conversationId: convId, kind: 'person', reason: 'spam', userId: peer, block: true),
          throwsA(isA<MessagingApiException>()));
      expect(api.privacyCalls, isEmpty);
    });

    Future<void> openSheet(WidgetTester tester, ReportTarget target) async {
      api.convs = [conv()];
      await tester.runAsync(() async {
        await ctrl.start();
        await settle();
      });
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(onPressed: () => showReportSheet(context, ctrl, target), child: const Text('open')),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> tapAndSettle(WidgetTester tester, Finder f) async {
      await tester.ensureVisible(f);
      await tester.pump();
      await tester.tap(f);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets('the message sheet sends the reason and the message', (tester) async {
      await openSheet(tester, ReportTarget.message(conversationId: convId, seq: 4, userId: peer, name: 'Tendai'));
      expect(find.text('Staff will see this message and nothing else from your chats.'), findsOneWidget);
      expect(find.text('Also block Tendai'), findsOneWidget);
      await tapAndSettle(tester, find.widgetWithText(FilledButton, 'Report'));
      expect(api.reportCalls, isEmpty, reason: 'no reason picked yet');
      await tapAndSettle(tester, find.text('Spam'));
      await tapAndSettle(tester, find.widgetWithText(FilledButton, 'Report'));
      expect(api.reportCalls.single,
          {'kind': 'message', 'conversationId': convId, 'reason': 'spam', 'seq': 4, 'userId': peer, 'note': ''});
      expect(find.text('Report sent. Thank you.'), findsOneWidget);
    });

    testWidgets('the person sheet can also block', (tester) async {
      await openSheet(tester, ReportTarget.person(conversationId: convId, userId: peer, name: 'Tendai'));
      await tapAndSettle(tester, find.text('Harassment or abuse'));
      await tapAndSettle(tester, find.text('Also block Tendai'));
      await tapAndSettle(tester, find.widgetWithText(FilledButton, 'Report'));
      expect(api.reportCalls.single['reason'], 'abuse');
      expect(api.privacyCalls.last, {'block': peer, 'blocked': true});
    });

    testWidgets('too many reports shows a plain message and keeps the sheet open', (tester) async {
      api.reportError = MessagingApiException(429, 'Too many requests');
      await openSheet(tester, ReportTarget.group(conversationId: convId, groupTitle: 'Family'));
      expect(find.text('Report "Family"'), findsOneWidget);
      expect(find.textContaining('Also block'), findsNothing);
      await tapAndSettle(tester, find.text('Scam or fraud'));
      await tapAndSettle(tester, find.widgetWithText(FilledButton, 'Report'));
      expect(find.text('You have sent a lot of reports today. Try again tomorrow.'), findsOneWidget);
      expect(find.text('Report "Family"'), findsOneWidget);
    });

    testWidgets('the chat menu offers Report for the other person', (tester) async {
      api.server[convId] = [msg(1, peer, 'Hi')];
      api.convs = [conv(lastSeq: 1, readSeq: 1)];
      socket.goOnline();
      await tester.runAsync(() async {
        await ctrl.start();
        await settle();
        await ctrl.openConversation(convId);
      });
      await tester.pumpWidget(MaterialApp(home: ConversationView(conversationId: convId, controller: ctrl)));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tapAndSettle(tester, find.byType(PopupMenuButton<String>));
      await tapAndSettle(tester, find.text('Report Tendai'));
      expect(find.text("Staff will see Tendai's last 5 messages in this chat and nothing else from your chats."), findsOneWidget);
    });
  });
}
