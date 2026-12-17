import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvvm_sip_demo/features/messaging/data/messaging_api.dart';
import 'package:mvvm_sip_demo/features/messaging/data/messaging_cache.dart';
import 'package:mvvm_sip_demo/features/messaging/data/messaging_models.dart';
import 'package:mvvm_sip_demo/features/messaging/data/messaging_socket.dart';
import 'package:mvvm_sip_demo/features/messaging/presentation/messaging_controller.dart';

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

  @override
  Future<({List<ChatMessage> messages, bool hasMore})> messages(String conversationId,
      {int? before, int? after, int limit = 50}) async {
    var list = List.of(server[conversationId] ?? const <ChatMessage>[]);
    if (after != null) {
      list = list.where((m) => m.seq! > after).take(limit).toList();
    } else {
      if (before != null) list = list.where((m) => m.seq! < before).toList();
      if (list.length > limit) list = list.sublist(list.length - limit);
    }
    return (messages: list, hasMore: list.length == limit);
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
}
